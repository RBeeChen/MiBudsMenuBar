import Foundation

enum RcspError: LocalizedError {
    case invalidFrame(String)
    case invalidCounter

    var errorDescription: String? {
        switch self {
        case .invalidFrame(let msg): return msg
        case .invalidCounter: return "RCSP 計數器超出範圍"
        }
    }
}

struct DeviceIdentity: Equatable {
    let vid: UInt16
    let pid: UInt16
    let firmwareVersion: String?

    var vidHex: String { String(format: "%04X", vid) }
    var pidHex: String { String(format: "%04X", pid) }

    var modelName: String? {
        DeviceCatalog.shared.deviceName(vid: vid, pid: pid)
    }

    var modelCodes: [String] {
        DeviceCatalog.shared.deviceCodes(vid: vid, pid: pid)
    }

    var products: [CatalogProduct] {
        DeviceCatalog.shared.models(vid: vid, pid: pid)
    }

    func describe() -> String {
        var model = modelName ?? "未知型號"
        if !modelCodes.isEmpty {
            model += " [\(modelCodes.joined(separator: ", "))]"
        }
        return "\(model) / VID: 0x\(vidHex) / PID: 0x\(pidHex)"
    }
}

struct RcspPacket: Equatable {
    let flags: UInt8
    let opcode: UInt8
    let payload: Data

    var isCommand: Bool { (flags & 0x80) != 0 }
    var requestsAck: Bool { (flags & 0x40) != 0 }

    var rawData: Data {
        var data = Data([0xFE, 0xDC, 0xBA, flags, opcode])
        let len = UInt16(payload.count)
        data.append(UInt8((len >> 8) & 0xFF))
        data.append(UInt8(len & 0xFF))
        data.append(payload)
        data.append(0xEF)
        return data
    }

    var rawHex: String {
        rawData.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

enum RcspCodec {
    static let header = Data([0xFE, 0xDC, 0xBA])
    static let terminator: UInt8 = 0xEF
    static let supportedTargetRoles: Set<UInt8> = [0, 4, 7]

    static func isSupportedTarget(flags: UInt8) -> Bool {
        supportedTargetRoles.contains(flags & 0x07)
    }

    /// GetTargetInfo with all fields requested and a caller-owned counter.
    static func buildIdentityRequest(counter: UInt8) -> Data {
        Data([0xFE, 0xDC, 0xBA, 0xC4, 0x02, 0x00, 0x05, counter, 0xFF, 0xFF, 0xFF, 0xFF, 0xEF])
    }

    static func buildCommandFrame(opcode: UInt8, counter: UInt8, payload: Data) -> Data {
        let bodyLen = UInt16(1 + payload.count)
        var frame = Data([
            0xFE, 0xDC, 0xBA, 0xC4, opcode,
            UInt8((bodyLen >> 8) & 0xFF),
            UInt8(bodyLen & 0xFF),
            counter
        ])
        frame.append(payload)
        frame.append(0xEF)
        return frame
    }

    static func buildNotificationAck(opcode: UInt8, sequence: UInt8) -> Data {
        Data([0xFE, 0xDC, 0xBA, 0x04, opcode, 0x00, 0x02, 0x00, sequence, 0xEF])
    }

    static func decodeVersion(_ data: Data) -> String? {
        guard data.count == 2 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        return "\(b0 >> 4).\(b0 & 0x0F).\(b1 >> 4).\(b1 & 0x0F)"
    }

    /// One-byte length/type TLV attributes; validates all boundaries first.
    static func parseInfoFields(_ data: Data) throws -> [UInt8: Data] {
        var fields: [UInt8: Data] = [:]
        let bytes = Array(data)
        var pos = 0
        while pos < bytes.count {
            let length = Int(bytes[pos])
            let end = pos + 1 + length
            guard length >= 1, end <= bytes.count else {
                throw RcspError.invalidFrame("裝置屬性長度無效")
            }
            let kind = bytes[pos + 1]
            guard fields[kind] == nil else {
                throw RcspError.invalidFrame("裝置屬性重複")
            }
            fields[kind] = Data(bytes[(pos + 2)..<end])
            pos = end
        }
        return fields
    }

    /// Decode VID/PID (type 0x03) and firmware version (type 0x01) from validated TLV list.
    static func parseIdentityFields(_ fields: Data) -> DeviceIdentity? {
        let bytes = Array(fields)
        var pos = 0
        var vid: UInt16?
        var pid: UInt16?
        var firmware: String?

        while pos < bytes.count {
            let length = Int(bytes[pos])
            let end = pos + 1 + length
            guard length >= 1, end <= bytes.count else { return nil }
            let kind = bytes[pos + 1]
            let value = Array(bytes[(pos + 2)..<end])
            if kind == 0x01 {
                if value.count >= 2 && firmware == nil {
                    firmware = decodeVersion(Data(value[0..<2]))
                }
            } else if kind == 0x03 {
                guard value.count == 4, vid == nil else { return nil }
                vid = (UInt16(value[0]) << 8) | UInt16(value[1])
                pid = (UInt16(value[2]) << 8) | UInt16(value[3])
            }
            pos = end
        }
        guard let v = vid, let p = pid else { return nil }
        return DeviceIdentity(vid: v, pid: p, firmwareVersion: firmware)
    }
}

/// Reassembles fragmented/coalesced Bluetooth bytes using the RCSP payload length.
final class RcspStreamParser {
    private var buffer: [UInt8] = []
    private var incompleteSince: TimeInterval?
    private let clock: () -> TimeInterval

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    var bufferedBytes: Int { buffer.count }

    func reset() {
        buffer.removeAll(keepingCapacity: false)
        incompleteSince = nil
    }

    /// Hand off an incomplete frame when switching from auth to normal IO.
    func takeBuffer() -> Data {
        let data = Data(buffer)
        reset()
        return data
    }

    private func findHeader(from startIndex: Int = 0) -> Int? {
        guard buffer.count >= startIndex + 3 else { return nil }
        for i in startIndex...(buffer.count - 3) {
            if buffer[i] == 0xFE && buffer[i + 1] == 0xDC && buffer[i + 2] == 0xBA {
                return i
            }
        }
        return nil
    }

    func feed(_ data: Data) -> [RcspPacket] {
        if !data.isEmpty {
            buffer.append(contentsOf: data)
        }
        var packets: [RcspPacket] = []
        while !buffer.isEmpty {
            guard let start = findHeader() else {
                // Keep a possible split header; discard unrelated stream noise.
                if buffer.count > 2 {
                    buffer = Array(buffer.suffix(2))
                }
                break
            }
            if start > 0 {
                buffer.removeFirst(start)
            }
            guard buffer.count >= 7 else { break }
            let payloadLength = (Int(buffer[5]) << 8) | Int(buffer[6])
            let frameLength = 8 + payloadLength
            if buffer.count < frameLength {
                let now = clock()
                if incompleteSince == nil {
                    incompleteSince = now
                }
                if now - (incompleteSince ?? now) >= 5.0 {
                    var foundRecovery = false
                    var searchFrom = 3
                    while let candidate = findHeader(from: searchFrom), candidate + 7 <= buffer.count {
                        let candLen = (Int(buffer[candidate + 5]) << 8) | Int(buffer[candidate + 6])
                        let end = candidate + 8 + candLen
                        if end <= buffer.count && buffer[end - 1] == RcspCodec.terminator {
                            buffer.removeFirst(candidate)
                            incompleteSince = nil
                            foundRecovery = true
                            break
                        }
                        searchFrom = candidate + 3
                    }
                    if foundRecovery { continue }
                }
                break
            }
            incompleteSince = nil
            if buffer[frameLength - 1] != RcspCodec.terminator {
                buffer.removeFirst(1)
                continue
            }
            let packet = RcspPacket(
                flags: buffer[3],
                opcode: buffer[4],
                payload: Data(buffer[7..<(frameLength - 1)])
            )
            packets.append(packet)
            buffer.removeFirst(frameLength)
        }
        return packets
    }
}
