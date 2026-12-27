import Foundation

enum AuthError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let msg): return msg
        }
    }
}

enum AuthPolicy: String {
    case auto = "auto"
    case commandAuth = "command_auth"
    case rawAuth = "raw_auth"
}

enum AuthState: String {
    case idle
    case waitingAnswer = "waiting_answer"
    case waitingChallenge = "waiting_challenge"
    case waitingResult = "waiting_result"
    case authenticated
    case failed
}

protocol AuthSessionProtocol: AnyObject {
    var authenticated: Bool { get }
    var state: AuthState { get }
    var lastError: String { get }
    func reset()
    func abort(reason: String)
    func start() throws
    func tick() throws
    /// Feeds raw bytes from the RFCOMM stream; returns any normal frames received AFTER mutual auth completes.
    func feed(_ data: Data) throws -> [Data]
}

/// Mutual RCSP 0x50/0x51 command authentication for the MIUI FD2D service.
final class CommandAuthSession: AuthSessionProtocol {
    private struct PendingKey: Hashable {
        let opcode: UInt8
        let sequence: UInt8
    }

    private struct PendingEntry {
        let frame: Data
        let retryInterval: TimeInterval
        var nextDeadline: TimeInterval
        var retries: Int
    }

    private struct CachedReply {
        let requestData: Data
        let replyFrame: Data
        var replayCount: Int
    }

    private let lock = NSRecursiveLock()
    private let send: (Data) -> Void
    private let clock: () -> TimeInterval
    private let timeout: TimeInterval
    private let parser: RcspStreamParser
    private let trace: ((String) -> Void)?

    private var counter: UInt8 = 0
    private var pending: [PendingKey: PendingEntry] = [:]
    private var cachedReplies: [PendingKey: CachedReply] = [:]
    private var expectedAnswer: Data?
    private var deadline: TimeInterval?

    private(set) var state: AuthState = .idle
    private(set) var lastError: String = ""

    var authenticated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state == .authenticated
    }

    init(
        send: @escaping (Data) -> Void,
        timeout: TimeInterval = 25.0,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        trace: ((String) -> Void)? = nil
    ) {
        self.send = send
        self.timeout = timeout
        self.clock = clock
        self.parser = RcspStreamParser(clock: clock)
        self.trace = trace
    }

    private func nextSequence() -> UInt8 {
        let seq = counter
        counter = counter &+ 1
        return seq
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        state = .idle
        lastError = ""
        pending.removeAll()
        cachedReplies.removeAll()
        expectedAnswer = nil
        deadline = nil
        parser.reset()
    }

    func abort(reason: String = "驗證已取消") {
        lock.lock()
        defer { lock.unlock() }
        reset()
        state = .failed
        lastError = reason
    }

    private func fail(_ reason: String) throws -> Never {
        trace?("command_auth failed: \(reason)")
        abort(reason: reason)
        throw AuthError.message(reason)
    }

    private func sendRequest(opcode: UInt8, payload: Data, retryInterval: TimeInterval) {
        let seq = nextSequence()
        let frame = AuthCodec.encodeAuth(opcode: opcode, sequence: seq, data: payload, isRequest: true)
        pending[PendingKey(opcode: opcode, sequence: seq)] = PendingEntry(
            frame: frame,
            retryInterval: retryInterval,
            nextDeadline: clock() + retryInterval,
            retries: 0
        )
        trace?(String(format: "command_auth tx req opcode=0x%02X seq=%d len=%d", opcode, seq, 1 + payload.count))
        send(frame)
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state == .idle else {
            throw AuthError.message("驗證工作階段已啟動，請先重設")
        }
        let challenge = SaferPlus.randomBytes(count: 16)
        expectedAnswer = try SaferPlus.challengeResponse(for: challenge)
        deadline = clock() + timeout
        state = .waitingAnswer
        var payload = Data([0x01])
        payload.append(challenge)
        sendRequest(opcode: 0x50, payload: payload, retryInterval: 2.0)
    }

    func tick() throws {
        lock.lock()
        defer { lock.unlock() }
        guard state != .idle && state != .failed && state != .authenticated else { return }
        let now = clock()
        if let dl = deadline, now >= dl {
            try fail("驗證工作階段逾時")
        }
        for key in Array(pending.keys) {
            guard var entry = pending[key] else { continue }
            if now >= entry.nextDeadline {
                if entry.retries >= 3 {
                    try fail("驗證回應逾時")
                }
                entry.retries += 1
                entry.nextDeadline = now + entry.retryInterval
                pending[key] = entry
                trace?(String(format: "command_auth retry opcode=0x%02X seq=%d attempt=%d", key.opcode, key.sequence, entry.retries))
                send(entry.frame)
            }
        }
    }

    func feed(_ data: Data) throws -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        try tick()

        var normalFrames: [Data] = []
        let packets = parser.feed(data)
        for packet in packets {
            let frame: AuthFrame?
            do {
                frame = try AuthCodec.decodeAuth(packet)
            } catch {
                try fail(error.localizedDescription)
            }

            if let frame, frame.isRequest {
                let key = PendingKey(opcode: frame.opcode, sequence: frame.sequence)
                if var cached = cachedReplies[key] {
                    if frame.data != cached.requestData {
                        try fail("驗證請求重複使用序號但資料不同")
                    }
                    if cached.replayCount < 3 {
                        cached.replayCount += 1
                        cachedReplies[key] = cached
                        send(cached.replyFrame)
                    }
                    continue
                }
            }

            if state == .authenticated {
                if packet.opcode != 0x50 && packet.opcode != 0x51 {
                    normalFrames.append(packet.rawData)
                }
                continue
            }

            if state == .idle || state == .failed {
                throw AuthError.message("驗證工作階段未啟用")
            }

            guard let frame else {
                // Non-auth data before READY is discarded, not replayed.
                continue
            }

            if !frame.isRequest {
                let key = PendingKey(opcode: frame.opcode, sequence: frame.sequence)
                guard pending[key] != nil else { continue }
                if frame.status != 0 {
                    try fail("耳機回傳驗證錯誤狀態")
                }
                pending.removeValue(forKey: key)

                if frame.opcode == 0x51 {
                    if frame.data != Data([0x01]) {
                        try fail("無效的驗證結果確認")
                    }
                    continue // Our ACK never authenticates the peer.
                }
                guard state == .waitingAnswer else {
                    try fail("未預期的驗證回應階段")
                }
                let bytes = Array(frame.data)
                guard bytes.count == 17, bytes[0] == 1 else {
                    try fail("驗證回答長度或版本無效")
                }
                guard let expected = expectedAnswer,
                      SaferPlus.constantTimeEqual(Data(bytes.dropFirst(1)), expected)
                else {
                    send(AuthCodec.encodeAuth(opcode: 0x51, sequence: nextSequence(), data: Data([0x01, 0x01])))
                    try fail("耳機驗證回答不符")
                }
                expectedAnswer = nil
                state = .waitingChallenge
                sendRequest(opcode: 0x51, payload: Data([0x01, 0x00]), retryInterval: 12.0)
            } else if frame.opcode == 0x50 {
                guard state == .waitingChallenge else {
                    try fail("耳機挑戰封包順序錯誤")
                }
                let bytes = Array(frame.data)
                guard bytes.count == 17, bytes[0] == 1 else {
                    try fail("耳機挑戰長度或版本無效")
                }
                let answer = try SaferPlus.challengeResponse(for: Data(bytes.dropFirst(1)))
                state = .waitingResult
                var replyData = Data([0x01])
                replyData.append(answer)
                let reply = AuthCodec.encodeAuth(opcode: 0x50, sequence: frame.sequence, data: replyData, isRequest: false)
                cachedReplies[PendingKey(opcode: 0x50, sequence: frame.sequence)] = CachedReply(
                    requestData: frame.data,
                    replyFrame: reply,
                    replayCount: 0
                )
                trace?(String(format: "command_auth tx resp opcode=0x50 seq=%d", frame.sequence))
                send(reply)
            } else {
                let bytes = Array(frame.data)
                guard state == .waitingResult, bytes.count == 2, bytes[0] == 1 else {
                    try fail("耳機驗證結果格式或階段無效")
                }
                let reply = AuthCodec.encodeAuth(opcode: 0x51, sequence: frame.sequence, data: Data([0x01]), isRequest: false)
                cachedReplies[PendingKey(opcode: 0x51, sequence: frame.sequence)] = CachedReply(
                    requestData: frame.data,
                    replyFrame: reply,
                    replayCount: 0
                )
                send(reply)
                if bytes[1] != 0 {
                    try fail("耳機拒絕了驗證")
                }
                state = .authenticated
                pending.removeAll()
                expectedAnswer = nil
                trace?("command_auth authenticated")
            }
        }

        if state == .authenticated {
            let tail = parser.takeBuffer()
            if !tail.isEmpty {
                normalFrames.append(tail)
            }
        }
        return normalFrames
    }
}
