import Foundation

struct SpatialCapabilities: Equatable {
    static let l71Model = "miwear.headphone.l71g"
    static let l71Ota4Firmware = "2.5.6.4"
    static let notSupport96kModels: Set<String> = ["n75", "n75g", "o71", "o71g"]

    static let audioModeLabels: [Int: String] = [
        0: "Xiaomi",
        1: "Dolby"
    ]

    static let sceneLabels: [Int: String] = [
        1: "標準",
        2: "音樂",
        3: "影片",
        4: "遊戲",
        5: "有聲書"
    ]

    let spatial: Bool
    let preference: Bool
    let headTracking: Bool
    let virtualSurround: Bool
    let audioModes: [Int]
    let scenes: [Int]
    let notifySound: Bool
    let legacyVirtualSurround: Bool
    let checkAptx96k: Bool

    var isSupported: Bool {
        spatial || notifySound || legacyVirtualSurround
            || (!scenes.isEmpty && spatial)
            || (audioModes.count > 1 && spatial)
    }

    var hasAudioModeSelector: Bool { spatial && audioModes.count > 1 }
    var hasScenes: Bool { spatial && !scenes.isEmpty }

    static func resolve(from caps: DeviceCapabilities) -> SpatialCapabilities {
        let funcs = caps.functions
        let code = (caps.model.split(separator: ".").last.map(String.init) ?? "").lowercased()

        let spatial = funcs.contains(2002)
        let preference = spatial && funcs.contains(2003)
        let headTracking = spatial && funcs.contains(2004)
        let virtualSurround = spatial && funcs.contains(2005)
        let legacyVirtual = funcs.contains(2001) && !virtualSurround

        var audioModes: [Int] = []
        if funcs.contains(2020), let arr = caps.options[2020]?["mode"] as? [Any] {
            var seen = Set<Int>()
            for item in arr {
                if let n = item as? Int, audioModeLabels[n] != nil, seen.insert(n).inserted {
                    audioModes.append(n)
                }
            }
        }

        var scenes: [Int] = []
        if funcs.contains(2009),
           let renderCfg = caps.options[2009]?["sound_render"] as? [String: Any],
           let arr = renderCfg["scenes"] as? [Any] {
            var seen = Set<Int>()
            for item in arr {
                if let n = item as? Int, sceneLabels[n] != nil, seen.insert(n).inserted {
                    scenes.append(n)
                }
            }
        }

        let notifySound: Bool
        if funcs.contains(2007) {
            if caps.model == l71Model || code == "l71" || code == "l71g" {
                notifySound = DeviceCapabilities.firmwareAtLeast(caps.firmwareVersion, l71Ota4Firmware)
            } else {
                notifySound = true
            }
        } else {
            notifySound = false
        }

        let check96k = spatial && (
            notSupport96kModels.contains(code)
            || (caps.options[2002]?["isNotSupportAptxAdaptive96k"] as? Bool) == true
        )

        return SpatialCapabilities(
            spatial: spatial,
            preference: preference,
            headTracking: headTracking,
            virtualSurround: virtualSurround,
            audioModes: audioModes,
            scenes: scenes,
            notifySound: notifySound,
            legacyVirtualSurround: legacyVirtual,
            checkAptx96k: check96k
        )
    }
}

struct SpatialState: Equatable {
    var spatialEnabled: Bool?
    var preference: Int?
    var headTracking: Bool?
    var virtualSurround: Bool?
    var audioMode: Int?
    var sceneEnabled: Bool?
    var scene: Int?
    var notifySound: Bool?
    var legacyVirtualSurround: Bool?
    var aptx96k: Bool?
}

enum SpatialProtocol {
    static let configSpatialWrite: UInt16 = 0x001D
    static let configSpatialRead: UInt16 = 0x001E
    static let configLegacyVirtualSurround: UInt16 = 0x0024
    static let configSceneRendering: UInt16 = 0x0036
    static let configNotifySound: UInt16 = 0x003A
    static let configBluetoothInfo: UInt16 = 0x004A
    static let configDolbyMode: UInt16 = 0x0068

    static func buildRead(counter: UInt8, configID: UInt16) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF3,
            counter: counter,
            payload: Data([UInt8((configID >> 8) & 0xFF), UInt8(configID & 0xFF)])
        )
    }

    static func encodeSpatialByte(
        enabled: Bool,
        preference: Int = 1,
        headTracking: Bool = false,
        virtualSurround: Bool = false
    ) -> UInt8 {
        let s: UInt8 = enabled ? 1 : 0
        let p: UInt8 = UInt8((preference & 0x03) << 1)
        let h: UInt8 = headTracking ? 0x08 : 0
        let v: UInt8 = virtualSurround ? 0x10 : 0
        return v | h | p | s
    }

    static func decodeSpatialByte(_ value: UInt8) -> (enabled: Bool, preference: Int, headTracking: Bool, virtualSurround: Bool) {
        (
            (value & 0x01) != 0,
            Int((value >> 1) & 0x03),
            (value & 0x08) != 0,
            (value & 0x10) != 0
        )
    }

    static func buildSpatialWrite(
        counter: UInt8,
        enabled: Bool,
        preference: Int = 1,
        headTracking: Bool = false,
        virtualSurround: Bool = false
    ) -> Data {
        let raw = encodeSpatialByte(
            enabled: enabled,
            preference: preference,
            headTracking: headTracking,
            virtualSurround: virtualSurround
        )
        return RcspCodec.buildCommandFrame(
            opcode: 0xF2,
            counter: counter,
            payload: Data([3, 0, UInt8(configSpatialWrite), raw])
        )
    }

    static func buildBoolWrite(counter: UInt8, configID: UInt16, enabled: Bool) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF2,
            counter: counter,
            payload: Data([3, UInt8((configID >> 8) & 0xFF), UInt8(configID & 0xFF), enabled ? 1 : 0])
        )
    }

    static func buildAudioModeWrite(counter: UInt8, mode: Int) -> Data {
        RcspCodec.buildCommandFrame(
            opcode: 0xF2,
            counter: counter,
            payload: Data([3, 0, UInt8(configDolbyMode), UInt8(mode)])
        )
    }

    static func buildSceneWrite(counter: UInt8, enabled: Bool, scene: Int?) -> Data {
        if enabled, let scene {
            return RcspCodec.buildCommandFrame(
                opcode: 0xF2,
                counter: counter,
                payload: Data([4, 0, UInt8(configSceneRendering), 1, UInt8(scene)])
            )
        }
        return RcspCodec.buildCommandFrame(
            opcode: 0xF2,
            counter: counter,
            payload: Data([3, 0, UInt8(configSceneRendering), 0])
        )
    }

    static func parseSpatialRecord(_ value: Data) -> (enabled: Bool, preference: Int, headTracking: Bool, virtualSurround: Bool)? {
        guard let first = value.first else { return nil }
        return decodeSpatialByte(first)
    }

    static func parseBluetoothInfo96k(_ value: Data) -> Bool? {
        let bytes = Array(value)
        guard bytes.count >= 3 else { return nil }
        if bytes[2] != 7 { return false }
        guard bytes.count >= 10 else { return nil }
        let rate = bytes[9]
        return (rate & 0x80) != 0 && (rate & 0x20) != 0
    }
}
