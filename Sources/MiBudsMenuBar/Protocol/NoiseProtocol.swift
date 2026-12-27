import Foundation

enum NoiseMode: Int, CaseIterable, Identifiable {
    case off = 0
    case anc = 1
    case transparency = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "關閉"
        case .anc: return "降噪"
        case .transparency: return "通透"
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "nosign"
        case .anc: return "headphones"
        case .transparency: return "ear"
        }
    }
}

enum NoiseAdaptiveTransport: String {
    case none
    case level
    case switchToggle = "switch"
    case unresolved
}

struct NoiseCapabilities: Equatable {
    static let ancFunctions: [Int] = [1002, 1003, 1006, 1007]
    static let transparencyFunctions: [Int] = [1004, 1005]
    static let oldAdaptiveModels: Set<String> = ["l76", "l77", "k73", "k73a", "l77s"]
    static let specialAncModel = "miwear.headphone.l71g"

    static let ancLevelLabels: [Int: String] = [
        0: "均衡",
        1: "輕度",
        2: "深度",
        3: "自適應",
        4: "抗風噪",
        5: "深度+"
    ]

    static let transparencyLevelLabels: [Int: String] = [
        0: "標準通透",
        1: "人聲增強",
        2: "環境聲增強",
        3: "人聲增強+"
    ]

    let modes: [NoiseMode]
    let ancLevels: [Int]
    let transparencyLevels: [Int]
    let adaptiveTransport: NoiseAdaptiveTransport
    let wearType: Int?
    let ancSchema: String
    let transparencySchema: String

    var isSupported: Bool { !modes.isEmpty }

    func levels(for mode: NoiseMode) -> [Int] {
        switch mode {
        case .anc: return ancLevels
        case .transparency: return transparencyLevels
        case .off: return []
        }
    }

    func specialLevels(for mode: NoiseMode) -> [Int] {
        if mode == .anc && ancSchema == "discrete_legacy" {
            return ancLevels.filter { $0 == 3 || $0 == 4 }
        }
        return []
    }

    func sliderLevels(for mode: NoiseMode) -> [Int] {
        let specials = Set(specialLevels(for: mode))
        return levels(for: mode).filter { !specials.contains($0) }
    }

    func levelLabel(mode: NoiseMode, value: Int) -> String {
        if mode == .anc && ancSchema == "discrete_legacy", let label = Self.ancLevelLabels[value] {
            return label
        }
        if mode == .transparency && transparencySchema == "discrete_legacy",
           let label = Self.transparencyLevelLabels[value] {
            return label
        }
        let all = levels(for: mode)
        if let idx = all.firstIndex(of: value) {
            return "等級 \(idx + 1)"
        }
        return "等級 \(value)"
    }

    /// Preferred display order in UI: 降噪 → 通透 → 關閉.
    var orderedDisplayModes: [NoiseMode] {
        [NoiseMode.anc, .transparency, .off].filter { modes.contains($0) }
    }

    static func resolve(from caps: DeviceCapabilities) -> NoiseCapabilities {
        let ancFID = ancFunctions.first { caps.functions.contains($0) }
        let transFID = transparencyFunctions.first { caps.functions.contains($0) }

        func gears(for fid: Int?) -> [Int] {
            guard let fid, let opts = caps.options[fid],
                  let arr = opts["tws_gear"] as? [Any]
            else { return [] }
            var seen = Set<Int>()
            var result: [Int] = []
            for item in arr {
                if let n = item as? Int, (0...255).contains(n), seen.insert(n).inserted {
                    result.append(n)
                }
            }
            return result
        }

        let ancOpts = ancFID.flatMap { caps.options[$0] } ?? [:]
        let code = (caps.model.split(separator: ".").last.map(String.init) ?? "").lowercased()
        let ancLevels = gears(for: ancFID)
        let transLevels = gears(for: transFID)

        let adaptiveTransport: NoiseAdaptiveTransport
        if ancFID != nil, ancLevels.contains(3),
           oldAdaptiveModels.contains(where: { code == $0 || code == $0 + "g" }) {
            adaptiveTransport = .level
        } else if ancFID != nil, (ancOpts["auto_fit"] as? Int) == 1 {
            adaptiveTransport = .switchToggle
        } else if let ancFID, caps.unresolvedOptions.contains("\(ancFID):ota_tws_gear") {
            adaptiveTransport = .unresolved
        } else {
            adaptiveTransport = .none
        }

        var wear = ancOpts["anc_wear_type"] as? Int
        if ["n76", "n76g", "k73", "k73g", "k73a", "k73ag", "k75", "k75g"].contains(code) {
            wear = 1
        } else if ["n77", "n77g", "m75a", "m75ag"].contains(code)
                    || (caps.model == specialAncModel && DeviceCapabilities.firmwareAtLeast(caps.firmwareVersion, "2.5.6.4")) {
            wear = 2
        }
        let validWear: Int? = (wear != nil && [1, 2, 3].contains(wear!)) ? wear : nil

        let ancSchema: String
        if caps.model == specialAncModel {
            ancSchema = "l71_special"
        } else if ancLevels == Array(0..<20) {
            ancSchema = "multilevel_20"
        } else if !ancLevels.isEmpty && ancLevels.allSatisfy({ ancLevelLabels[$0] != nil }) {
            ancSchema = "discrete_legacy"
        } else {
            ancSchema = "unknown"
        }

        let transSchema: String = (!transLevels.isEmpty && transLevels.allSatisfy { transparencyLevelLabels[$0] != nil })
            ? "discrete_legacy" : "unknown"

        var modes: [NoiseMode] = []
        if ancFID != nil || transFID != nil {
            modes.append(.off)
            if ancFID != nil { modes.append(.anc) }
            if transFID != nil { modes.append(.transparency) }
        }

        return NoiseCapabilities(
            modes: modes,
            ancLevels: ancLevels,
            transparencyLevels: transLevels,
            adaptiveTransport: adaptiveTransport,
            wearType: validWear,
            ancSchema: ancSchema,
            transparencySchema: transSchema
        )
    }
}

struct NoiseState: Equatable {
    var mode: Int
    var level: Int?
    var extra: Data = Data()
    var adaptive: Bool?
    var wear: UInt8?

    var noiseMode: NoiseMode? { NoiseMode(rawValue: mode) }
}

enum NoiseProtocol {
    static let configNoise: UInt16 = 11      // 0x000B
    static let configWear: UInt16 = 12       // 0x000C
    static let configAdaptive: UInt16 = 37   // 0x0025

    static func wearRequirement(capabilities: NoiseCapabilities, wear: UInt8?, mode: NoiseMode) -> String? {
        guard mode != .off, let wear, let wearType = capabilities.wearType, wearType != 1 else {
            return nil
        }
        let left = (wear & 8) != 0
        let right = (wear & 4) != 0
        if !left && !right {
            return "請至少佩戴一隻耳機後再調整噪音控制。"
        }
        if mode == .anc && wearType == 3 && !(left && right) {
            return "請佩戴雙耳後再調整降噪模式。"
        }
        return nil
    }

    static func buildMode(counter: UInt8, mode: NoiseMode) -> Data {
        RcspCodec.buildCommandFrame(opcode: 0x08, counter: counter, payload: Data([2, 4, UInt8(mode.rawValue)]))
    }

    static func buildLevel(counter: UInt8, mode: NoiseMode, level: Int) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF2,
            counter: counter,
            payload: Data([4, 0, 11, UInt8(mode.rawValue), UInt8(level)])
        )
    }

    static func buildRead(counter: UInt8, configID: UInt16 = configNoise) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF3,
            counter: counter,
            payload: Data([UInt8((configID >> 8) & 0xFF), UInt8(configID & 0xFF)])
        )
    }

    static func buildAdaptiveWrite(counter: UInt8, enabled: Bool) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF2,
            counter: counter,
            payload: Data([3, 0, 37, enabled ? 1 : 0])
        )
    }

    static func parseNoiseState(_ data: Data) throws -> NoiseState {
        let records = try parseConfigRecords(data)
        guard let value = records[configNoise], value.count >= 2 else {
            throw ConfigTransportError.invalidData("缺少或不完整的噪音控制狀態")
        }
        let bytes = Array(value)
        return NoiseState(mode: Int(bytes[0]), level: Int(bytes[1]), extra: Data(bytes.dropFirst(2)))
    }

    static func parseAdaptiveState(_ data: Data) throws -> Bool {
        let records = try parseConfigRecords(data)
        guard let value = records[configAdaptive], value.count == 1, value[value.startIndex] <= 1 else {
            throw ConfigTransportError.invalidData("無效的自適應降噪狀態")
        }
        return value[value.startIndex] == 1
    }
}
