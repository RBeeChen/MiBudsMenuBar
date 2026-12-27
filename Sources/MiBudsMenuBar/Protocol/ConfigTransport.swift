import Foundation

enum ConfigTransportError: LocalizedError {
    case disconnected(String)
    case connectionChanged(String)
    case timeout(String)
    case rejected(namespace: String, code: UInt8)
    case invalidData(String)

    var errorDescription: String? {
        switch self {
        case .disconnected(let ns): return "[\(ns)] 耳機尚未連線或工作階段未就緒"
        case .connectionChanged(let ns): return "[\(ns)] 請求期間連線發生變更"
        case .timeout(let ns): return "[\(ns)] 裝置回應逾時"
        case .rejected(let ns, let code):
            return String(format: "[%@] 裝置拒絕了指令（狀態 0x%02X）", ns, code)
        case .invalidData(let msg): return msg
        }
    }
}

/// Validates complete length-prefixed RCSP CommonConfig records, including FF/0034 extended length.
func parseConfigRecords(_ data: Data) throws -> [UInt16: Data] {
    var records: [UInt16: Data] = [:]
    let bytes = Array(data)
    var pos = 0
    while pos < bytes.count {
        let length = Int(bytes[pos])
        guard pos + 3 <= bytes.count else {
            throw ConfigTransportError.invalidData("設定資料不完整")
        }
        let configID = (UInt16(bytes[pos + 1]) << 8) | UInt16(bytes[pos + 2])
        let end: Int
        if length == 0xFF {
            guard configID == 0x0034, pos + 5 <= bytes.count else {
                throw ConfigTransportError.invalidData("無效的延伸設定欄位長度")
            }
            let extLen = (Int(bytes[pos + 3]) << 8) | Int(bytes[pos + 4])
            end = pos + 5 + extLen
        } else {
            end = pos + 1 + length
        }
        guard length >= 2, end <= bytes.count, records[configID] == nil else {
            throw ConfigTransportError.invalidData("設定記錄長度無效或重複")
        }
        records[configID] = Data(bytes[(pos + 3)..<end])
        pos = end
    }
    return records
}

/// Encodes one length-prefixed CommonConfig record (length byte + 2-byte BE config ID + value).
func encodeConfigRecord(configID: UInt16, value: Data) -> Data {
    var out = Data()
    out.append(UInt8(value.count + 2))
    out.append(UInt8((configID >> 8) & 0xFF))
    out.append(UInt8(configID & 0xFF))
    out.append(value)
    return out
}

/// Shared serialized RCSP config transactions; only the Bluetooth listener calls `feedPackets`.
final class RcspConfigTransport: @unchecked Sendable {
    private final class PendingRequest {
        let opcode: UInt8
        let counter: UInt8
        let configID: UInt16?
        let namespace: String
        var completed = false
        var error: Error?
        var data = Data()

        init(opcode: UInt8, counter: UInt8, configID: UInt16?, namespace: String) {
            self.opcode = opcode
            self.counter = counter
            self.configID = configID
            self.namespace = namespace
        }
    }

    private let serialLock = NSRecursiveLock()
    private let condition = NSCondition()
    private var counter: UInt8 = 0xA0
    private var _generation: Int = 0
    private var pending: PendingRequest?
    private var cachedValues: [UInt16: (revision: Int, value: Data)] = [:]
    private var _revision: Int = 0

    var isConnected: () -> Bool = { false }
    var sendFrame: (Data) -> Void = { _ in }

    var generation: Int {
        condition.lock()
        defer { condition.unlock() }
        return _generation
    }

    var revision: Int {
        condition.lock()
        defer { condition.unlock() }
        return _revision
    }

    func reset(reason: String) {
        condition.lock()
        _generation += 1
        cachedValues.removeAll()
        _revision += 1
        if let req = pending {
            req.error = ConfigTransportError.connectionChanged(req.namespace)
            req.completed = true
        }
        condition.broadcast()
        condition.unlock()
    }

    func withTransaction<T>(_ body: () throws -> T) rethrows -> T {
        serialLock.lock()
        defer { serialLock.unlock() }
        return try body()
    }

    @discardableResult
    func feedPackets(_ packets: [RcspPacket]) -> Bool {
        var matched = false
        condition.lock()
        defer { condition.unlock() }

        for packet in packets {
            guard let req = pending, !req.completed,
                  !packet.isCommand,
                  RcspCodec.isSupportedTarget(flags: packet.flags),
                  packet.opcode == req.opcode,
                  packet.payload.count >= 2
            else { continue }

            let bytes = Array(packet.payload)
            let status = bytes[0]
            let pktCounter = bytes[1]
            guard pktCounter == req.counter else { continue }

            let body = Data(bytes.dropFirst(2))
            if status == 0 && req.opcode == 0xF3, let cfg = req.configID {
                guard !body.isEmpty else { continue }
                do {
                    let records = try parseConfigRecords(body)
                    if records[cfg] == nil { continue }
                } catch {
                    req.error = error
                    req.completed = true
                    condition.broadcast()
                    matched = true
                    continue
                }
            }

            matched = true
            if status != 0 {
                req.error = ConfigTransportError.rejected(namespace: req.namespace, code: status)
            }
            req.data = body
            req.completed = true
            condition.broadcast()
        }
        return matched
    }

    func notify(session: Int, records: [UInt16: Data]) {
        condition.lock()
        defer { condition.unlock() }
        guard session == _generation else { return }
        _revision += 1
        for (cfg, value) in records {
            cachedValues[cfg] = (_revision, value)
        }
        condition.broadcast()
    }

    func exchange(
        opcode: UInt8,
        builder: (UInt8) throws -> Data,
        timeout: TimeInterval,
        session: Int,
        configID: UInt16?,
        namespace: String
    ) throws -> Data {
        serialLock.lock()
        defer { serialLock.unlock() }

        condition.lock()
        guard session == _generation, isConnected() else {
            condition.unlock()
            throw ConfigTransportError.disconnected(namespace)
        }

        let seq = counter
        counter = counter &+ 1
        if counter == 0x90 { counter = 0x91 } // Reserve legacy mode counter

        let req = PendingRequest(opcode: opcode, counter: seq, configID: configID, namespace: namespace)
        pending = req
        condition.unlock()

        defer {
            condition.lock()
            if pending === req { pending = nil }
            condition.unlock()
        }

        let frame = try builder(seq)
        sendFrame(frame)

        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !req.completed {
            if Date() >= deadline {
                throw ConfigTransportError.timeout(namespace)
            }
            condition.wait(until: deadline)
        }
        if let err = req.error {
            throw err
        }
        guard session == _generation else {
            throw ConfigTransportError.connectionChanged(namespace)
        }
        return req.data
    }

    /// Read / await fresh F4 notifications after one write within a fixed budget.
    func confirm<T>(
        configID: UInt16,
        parser: (Data) throws -> T,
        read: (TimeInterval) throws -> T,
        matches: (T) -> Bool,
        timeout: TimeInterval,
        session: Int,
        initialRevision: Int,
        namespace: String
    ) throws -> (confirmed: Bool, actual: T?) {
        let deadline = Date().addingTimeInterval(timeout)
        var lastRevision = initialRevision
        var actual: T?

        while true {
            condition.lock()
            if session != _generation || !isConnected() {
                condition.unlock()
                throw ConfigTransportError.connectionChanged(namespace)
            }
            if let cached = cachedValues[configID], cached.revision > lastRevision {
                let recordData = encodeConfigRecord(configID: configID, value: cached.value)
                condition.unlock()
                let parsed = try parser(recordData)
                actual = parsed
                if matches(parsed) {
                    return (true, parsed)
                }
                condition.lock()
            }
            lastRevision = _revision
            let remaining = deadline.timeIntervalSinceNow
            condition.unlock()

            if remaining <= 0 {
                return (false, actual)
            }

            do {
                let readVal = try read(min(0.4, remaining))
                actual = readVal
                if session != generation {
                    throw ConfigTransportError.connectionChanged(namespace)
                }
                if Date() <= deadline && matches(readVal) {
                    return (true, readVal)
                }
            } catch ConfigTransportError.timeout {
                // Retry within deadline
            }

            condition.lock()
            let waitUntil = min(deadline, Date().addingTimeInterval(0.2))
            if session == _generation && _revision == lastRevision && waitUntil > Date() {
                condition.wait(until: waitUntil)
            }
            condition.unlock()
        }
    }
}
