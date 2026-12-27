import Foundation

struct EqBand: Equatable, Identifiable {
    var id: Int { frequency }
    let frequency: Int
    var gain: Int
}

struct CustomEq: Equatable {
    let mode: Int
    let bound: Int
    let minimum: Int
    let eqID: Int
    let name: Data
    var bands: [EqBand]
}

struct EqState: Equatable {
    var profile: Int?
    var custom: CustomEq?
}

enum EqualizerProtocol {
    static let configProfile: UInt16 = 7
    static let configCustom: UInt16 = 55

    static let profileLabels: [Int: String] = [
        0: "預設",
        1: "人聲",
        2: "Rock",
        3: "古典（舊版）",
        4: "Pop",
        5: "低音",
        6: "高音",
        7: "增強",
        10: "自訂",
        11: "古典",
        12: "發燒級",
        13: "降低低音",
        14: "Harman",
        15: "Harman Master",
        16: "標準",
        17: "戶外",
        18: "水下",
        21: "均衡"
    ]

    static func label(for profileID: Int) -> String {
        profileLabels[profileID] ?? String(format: "0x%02X", profileID)
    }

    static func buildRead(counter: UInt8, configID: UInt16) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF3,
            counter: counter,
            payload: Data([UInt8((configID >> 8) & 0xFF), UInt8(configID & 0xFF)])
        )
    }

    private static func buildWrite(counter: UInt8, configID: UInt16, value: Data) throws -> Data {
        let len = 2 + value.count
        guard len <= 255 else {
            throw ConfigTransportError.invalidData("等化器資料超出長度上限")
        }
        var payload = Data([UInt8(len), UInt8((configID >> 8) & 0xFF), UInt8(configID & 0xFF)])
        payload.append(value)
        return RcspCodec.buildCommandFrame(opcode: 0xF2, counter: counter, payload: payload)
    }

    static func buildProfileWrite(counter: UInt8, profile: Int) throws -> Data {
        guard profileLabels[profile] != nil else {
            throw ConfigTransportError.invalidData("此裝置不支援該等化器設定檔")
        }
        return try buildWrite(counter: counter, configID: configProfile, value: Data([UInt8(profile)]))
    }

    static func buildCustomEqWrite(counter: UInt8, bands: [EqBand], bound: Int, preview: Bool) throws -> Data {
        guard !bands.isEmpty, (1...127).contains(bound), (9 + 3 * bands.count) < 255 else {
            throw ConfigTransportError.invalidData("自訂等化器資料無效")
        }
        var value = preview
            ? Data([0x05, 0x01, 0x01])
            : Data([0x01, 0x0A, 0x01, 0x01, 0x01, 0x00])
        value.append(UInt8(bands.count))
        for band in bands {
            guard (1...65535).contains(band.frequency), (-bound...bound).contains(band.gain) else {
                throw ConfigTransportError.invalidData("等化器頻段數值超出範圍")
            }
            value.append(UInt8((band.frequency >> 8) & 0xFF))
            value.append(UInt8(band.frequency & 0xFF))
            let encodedGain: UInt8 = band.gain >= 0 ? UInt8(band.gain) : UInt8(128 - band.gain)
            value.append(encodedGain)
        }
        return try buildWrite(counter: counter, configID: configCustom, value: value)
    }

    static func buildReset(counter: UInt8) throws -> Data {
        try buildWrite(counter: counter, configID: configCustom, value: Data([0x04, 0x01, 0x01, 0x01]))
    }

    static func parseProfile(_ data: Data) throws -> Int {
        let records = try parseConfigRecords(data)
        guard let value = records[configProfile], value.count == 1 else {
            throw ConfigTransportError.invalidData("等化器設定檔資料無效")
        }
        return Int(value[value.startIndex])
    }

    static func parseCustomEq(_ data: Data) throws -> CustomEq {
        let records = try parseConfigRecords(data)
        guard let value = records[configCustom] else {
            throw ConfigTransportError.invalidData("缺少自訂等化器資料")
        }
        let bytes = Array(value)
        guard bytes.count >= 7, bytes[0] == 1, bytes[4] == 1 else {
            throw ConfigTransportError.invalidData("自訂等化器格式無效")
        }
        let nameLen = Int(bytes[5])
        let offset = 6 + nameLen
        guard offset < bytes.count else {
            throw ConfigTransportError.invalidData("自訂等化器長度無效")
        }
        let count = Int(bytes[offset])
        let bound = bytes[2] == 0 ? 10 : Int(bytes[2])
        guard count > 0, count <= 81, bound <= 127, bytes.count == offset + 1 + 3 * count else {
            throw ConfigTransportError.invalidData("自訂等化器頻段資料不完整")
        }
        var bands: [EqBand] = []
        var pos = offset + 1
        for _ in 0..<count {
            let freq = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1])
            let rawGain = Int(bytes[pos + 2])
            let gain = rawGain < 128 ? rawGain : (128 - rawGain)
            guard freq > 0, abs(gain) <= bound else {
                throw ConfigTransportError.invalidData("自訂等化器頻段數值無效")
            }
            bands.append(EqBand(frequency: freq, gain: gain))
            pos += 3
        }
        return CustomEq(
            mode: Int(bytes[1]),
            bound: bound,
            minimum: Int(bytes[3]),
            eqID: Int(bytes[4]),
            name: Data(bytes[6..<offset]),
            bands: bands
        )
    }
}
