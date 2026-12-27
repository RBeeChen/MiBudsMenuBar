import Foundation

/// Mutual raw SPP authentication for XiaoAI and standard SPP services.
/// Wire messages: 00 + challenge[16], 01 + answer[16], 02 + ASCII "pass".
final class RawAuthSession: AuthSessionProtocol {
    static let authPass = Data([0x02, 0x70, 0x61, 0x73, 0x73])

    private let lock = NSRecursiveLock()
    private let send: (Data) -> Void
    private let clock: () -> TimeInterval
    private let timeout: TimeInterval
    private let trace: ((String) -> Void)?

    private var buffer: [UInt8] = []
    private var challengeFrame: Data?
    private var expectedAnswer: Data?
    private var ownVerifiedAnswer: Data?
    private var peerChallenge: Data?
    private var peerAnswer: Data?
    private var deadline: TimeInterval?
    private var nextSend: TimeInterval?
    private var attempts = 0
    private var replays = 0

    private(set) var state: AuthState = .idle
    private(set) var lastError: String = ""

    var authenticated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state == .authenticated
    }

    init(
        send: @escaping (Data) -> Void,
        timeout: TimeInterval = 9.5,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        trace: ((String) -> Void)? = nil
    ) {
        self.send = send
        self.timeout = timeout
        self.clock = clock
        self.trace = trace
    }

    static func responseMessage(for challengeMessage: Data) throws -> Data {
        guard challengeMessage.count == 17, challengeMessage.first == 0x00 else {
            throw AuthError.message("Raw 驗證挑戰格式無效")
        }
        let challenge = Data(challengeMessage.dropFirst(1))
        var answer = Data([0x01])
        answer.append(try SaferPlus.challengeResponse(for: challenge))
        return answer
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        state = .idle
        lastError = ""
        buffer.removeAll()
        challengeFrame = nil
        expectedAnswer = nil
        ownVerifiedAnswer = nil
        peerChallenge = nil
        peerAnswer = nil
        deadline = nil
        nextSend = nil
        attempts = 0
        replays = 0
    }

    func abort(reason: String = "驗證已取消") {
        lock.lock()
        defer { lock.unlock() }
        reset()
        state = .failed
        lastError = reason
    }

    private func fail(_ reason: String) throws -> Never {
        trace?("raw_auth failed: \(reason)")
        abort(reason: reason)
        throw AuthError.message(reason)
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state == .idle else {
            throw AuthError.message("Raw 驗證工作階段已啟動，請先重設")
        }
        let challenge = SaferPlus.randomBytes(count: 16)
        var msg = Data([0x00])
        msg.append(challenge)
        challengeFrame = msg
        expectedAnswer = try Self.responseMessage(for: msg)
        let now = clock()
        deadline = now + timeout
        nextSend = now + 0.5
        state = .waitingAnswer
        trace?("raw_auth started")
    }

    func tick() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state != .idle && state != .failed && state != .authenticated else { return }
        let now = clock()
        if let dl = deadline, now >= dl {
            try fail("Raw 驗證工作階段逾時")
        }
        if state == .waitingAnswer, attempts < 3, let ns = nextSend, now >= ns, let msg = challengeFrame {
            attempts += 1
            nextSend = now + 3.0
            trace?("raw_auth tx challenge attempt=\(attempts)")
            send(msg)
        }
    }

    func feed(_ data: Data) throws -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        try tick()

        if state == .authenticated {
            return data.isEmpty ? [] : [data]
        }
        if state == .idle || state == .failed {
            throw AuthError.message("Raw 驗證工作階段未啟用")
        }
        buffer.append(contentsOf: data)

        while !buffer.isEmpty {
            let kind = buffer[0]

            // Handle idempotent exact repeats of already-verified messages.
            let cached: (Data, Data)? = {
                if kind == 1, let ans = ownVerifiedAnswer { return (ans, Self.authPass) }
                if kind == 0, let pc = peerChallenge, let pa = peerAnswer { return (pc, pa) }
                return nil
            }()

            if let (expectedRepeat, replayFrame) = cached {
                guard buffer.count >= 17 else { break }
                if Data(buffer.prefix(17)) != expectedRepeat {
                    try fail("Raw 驗證重試資料不符")
                }
                buffer.removeFirst(17)
                if replays < 3 {
                    replays += 1
                    send(replayFrame)
                }
                continue
            }

            let expectedType: UInt8
            switch state {
            case .waitingAnswer: expectedType = 1
            case .waitingChallenge: expectedType = 0
            case .waitingResult: expectedType = 2
            default: try fail("Raw 驗證狀態錯誤")
            }

            if kind != expectedType {
                try fail("收到未預期的 Raw 驗證訊息或階段錯誤")
            }

            let size = (expectedType == 2) ? 5 : 17
            if expectedType == 2 {
                let prefix = Data(buffer.prefix(min(size, buffer.count)))
                if !Self.authPass.starts(with: prefix) {
                    try fail("耳機拒絕了 Raw 驗證或回傳無效結果")
                }
            }

            guard buffer.count >= size else { break }
            let message = Data(buffer.prefix(size))
            buffer.removeFirst(size)

            switch state {
            case .waitingAnswer:
                guard let expected = expectedAnswer,
                      SaferPlus.constantTimeEqual(message, expected)
                else {
                    try fail("Raw 驗證回答不符")
                }
                ownVerifiedAnswer = message
                challengeFrame = nil
                expectedAnswer = nil
                nextSend = nil
                state = .waitingChallenge
                send(Self.authPass)
            case .waitingChallenge:
                let answer = try Self.responseMessage(for: message)
                peerChallenge = message
                peerAnswer = answer
                state = .waitingResult
                send(answer)
            case .waitingResult:
                state = .authenticated
                deadline = nil
                nextSend = nil
                challengeFrame = nil
                expectedAnswer = nil
                let tail = Data(buffer)
                buffer.removeAll()
                trace?("raw_auth authenticated")
                return tail.isEmpty ? [] : [tail]
            default:
                break
            }
        }
        return []
    }
}
