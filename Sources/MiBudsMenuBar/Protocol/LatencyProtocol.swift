import Foundation

enum LatencyProtocol {
    static let configID: UInt16 = 0x002F

    static func buildRead(counter: UInt8) -> Data {
        Data([0xFE, 0xDC, 0xBA, 0xC4, 0xF3, 0x00, 0x03, counter, 0x00, 0x2F, 0xEF])
    }

    static func buildWrite(counter: UInt8, enabled: Bool) -> Data {
        Data([0xFE, 0xDC, 0xBA, 0xC4, 0xF2, 0x00, 0x05, counter, 0x03, 0x00, 0x2F, enabled ? 0x01 : 0x00, 0xEF])
    }

    static func parseState(_ data: Data) throws -> Bool {
        let records = try parseConfigRecords(data)
        guard let value = records[configID], value.count == 1 else {
            throw ConfigTransportError.invalidData("遊戲模式狀態未知")
        }
        let byte = value[value.startIndex]
        guard byte == 0 || byte == 1 else {
            throw ConfigTransportError.invalidData("遊戲模式狀態未知")
        }
        return byte == 1
    }
}
