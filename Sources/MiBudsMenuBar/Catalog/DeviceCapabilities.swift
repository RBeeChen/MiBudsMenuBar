import Foundation

enum CapabilityFeature: String, Hashable {
    case battery
    case eq
    case customEQ = "custom_eq"
    case gestures
    case latency
    case noise
    case spatial
}

/// Catalog-driven capabilities resolved strictly from the selected device's `func_list` and `extra_data`.
/// No model allowlists or hardware certification gates.
struct DeviceCapabilities {
    let model: String
    let name: String
    let functions: Set<Int>
    let options: [Int: [String: Any]]
    let available: Set<CapabilityFeature>
    let profiles: [Int]
    let gestures: [Int: [Int]]
    let catalogEffects: [Int]
    let firmwareVersion: String?
    let unresolvedOptions: Set<String>
    let singleBody: Bool

    static let empty = DeviceCapabilities(
        model: "",
        name: "",
        functions: [],
        options: [:],
        available: [],
        profiles: [],
        gestures: [:],
        catalogEffects: [],
        firmwareVersion: nil,
        unresolvedOptions: [],
        singleBody: false
    )

    func supports(_ feature: CapabilityFeature) -> Bool {
        available.contains(feature)
    }

    var noise: NoiseCapabilities { NoiseCapabilities.resolve(from: self) }
    var spatial: SpatialCapabilities { SpatialCapabilities.resolve(from: self) }

    static func versionParts(_ value: String?) -> [Int]? {
        guard let value else { return nil }
        let parts = value.split(separator: ".")
        guard parts.count == 4 else { return nil }
        let ints = parts.compactMap { Int($0) }
        return ints.count == 4 ? ints : nil
    }

    static func firmwareAtLeast(_ current: String?, _ required: String?) -> Bool {
        guard let c = versionParts(current), let r = versionParts(required) else { return false }
        return c.lexicographicallyPrecedes(r) == false
    }

    private static func resolveOptions(_ raw: [Int: [String: Any]], firmware: String?) -> ([Int: [String: Any]], Set<String>) {
        var resolved = raw
        var unresolved = Set<String>()
        let rules: [(key: String, target: String, field: String)] = [
            ("ota_tws_gear", "tws_gear", "gears"),
            ("ota_sound_effect", "sound_effect", "effects")
        ]
        for (fid, var data) in resolved {
            for rule in rules {
                guard let alternatives = data[rule.key] as? [[String: Any]] else { continue }
                for alt in alternatives {
                    let appVersion = alt["app_version"] as? String ?? ""
                    if !appVersion.isEmpty || versionParts(firmware) == nil {
                        unresolved.insert("\(fid):\(rule.key)")
                        continue
                    }
                    if firmwareAtLeast(firmware, alt["fw_version"] as? String),
                       let arr = alt[rule.field] as? [Any] {
                        data[rule.target] = (rule.target == "tws_gear") ? arr : ["effects": arr]
                    }
                }
            }
            resolved[fid] = data
        }
        return (resolved, unresolved)
    }

    static func resolve(deviceName: String, identity: DeviceIdentity?) -> DeviceCapabilities {
        let candidates: [CatalogProduct] = identity?.products ?? DeviceCatalog.shared.models(byName: deviceName)
        let normName = DeviceCatalog.normalize(deviceName)
        let exact = candidates.filter { DeviceCatalog.normalize($0.name) == normName }
        let picked = exact.isEmpty ? candidates : exact
        guard picked.count == 1, let product = picked.first else {
            return .empty
        }

        var rawOptions: [Int: [String: Any]] = [:]
        var funcIDs = Set<Int>()
        for fn in product.functions {
            funcIDs.insert(fn.funcID)
            rawOptions[fn.funcID] = fn.extraData
        }

        let firmware = identity?.firmwareVersion
        let (options, unresolved) = resolveOptions(rawOptions, firmware: firmware)

        // EQ catalog effects (2016 sound_effect.effects or legacy 2006 sound_effect)
        var catalogEffects: [Int] = []
        if let se = options[2016]?["sound_effect"] {
            if let dict = se as? [String: Any], let arr = dict["effects"] as? [Any] {
                catalogEffects = arr.compactMap { $0 as? Int }
            } else if let arr = se as? [Any] {
                catalogEffects = arr.compactMap { $0 as? Int }
            }
        }
        if catalogEffects.isEmpty, let legacy = options[2006]?["sound_effect"] as? [Any] {
            catalogEffects = legacy.compactMap { $0 as? Int }
        }
        var seenEffects = Set<Int>()
        catalogEffects = catalogEffects.filter { seenEffects.insert($0).inserted }

        // Keep profile 10 (Custom EQ) whenever reported in the device's catalog options!
        let profiles = catalogEffects.filter { EqualizerProtocol.profileLabels[$0] != nil }

        // Gestures
        var gestures: [Int: [Int]] = [:]
        for (fid, gesture) in GestureProtocol.gestureFunctionTypes {
            if let arr = options[fid]?["click_action"] as? [Any] {
                let validTable = GestureProtocol.actions(for: gesture)
                var seen = Set<Int>()
                let allowed = arr.compactMap { $0 as? Int }.filter { validTable[$0] != nil && seen.insert($0).inserted }
                if !allowed.isEmpty {
                    gestures[gesture] = allowed
                }
            }
        }
        let swipe = GestureProtocol.gestureFunctionTypes[4011] ?? 5
        var actionsByConfig: [UInt16: [Int]] = [:]
        for (gesture, actions) in gestures where gesture != swipe {
            actionsByConfig[GestureProtocol.configID(for: gesture), default: []].append(contentsOf: actions)
        }
        for (fid, gesture) in GestureProtocol.gestureFunctionTypes where funcIDs.contains(fid) && gesture != swipe {
            if let shared = actionsByConfig[GestureProtocol.configID(for: gesture)], !shared.isEmpty {
                var seen = Set<Int>()
                let combined = (gestures[gesture] ?? []) + shared
                gestures[gesture] = combined.filter { seen.insert($0).inserted }
            }
        }

        // Component registry
        var available = Set<CapabilityFeature>()
        available.insert(.battery)
        if funcIDs.contains(2006) || funcIDs.contains(2016) { available.insert(.eq) }
        if catalogEffects.contains(10) { available.insert(.customEQ) }
        if GestureProtocol.gestureFunctionTypes.keys.contains(where: { funcIDs.contains($0) }) {
            available.insert(.gestures)
        }
        if funcIDs.contains(3011) { available.insert(.latency) }
        let noiseIDs = NoiseCapabilities.ancFunctions + NoiseCapabilities.transparencyFunctions
        if noiseIDs.contains(where: { funcIDs.contains($0) }) { available.insert(.noise) }
        let spatialIDs = [2001, 2002, 2003, 2004, 2005, 2007, 2009, 2020]
        if spatialIDs.contains(where: { funcIDs.contains($0) }) { available.insert(.spatial) }

        return DeviceCapabilities(
            model: product.model,
            name: product.name,
            functions: funcIDs,
            options: options,
            available: available,
            profiles: profiles,
            gestures: gestures,
            catalogEffects: catalogEffects,
            firmwareVersion: firmware,
            unresolvedOptions: unresolved,
            singleBody: product.headphoneType == 2
        )
    }
}
