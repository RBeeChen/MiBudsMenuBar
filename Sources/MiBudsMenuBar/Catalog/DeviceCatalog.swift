import Foundation

struct CatalogFunction {
    let funcID: Int
    let extraData: [String: Any]
}

struct CatalogProduct {
    let model: String
    let name: String
    let vid: UInt16
    let pid: UInt16
    let aliases: [String]
    let headphoneType: Int?
    let functions: [CatalogFunction]
}

/// 100% offline bundled device catalog. Zero network calls, zero Xiaomi CDN URLs.
final class DeviceCatalog {
    static let shared = DeviceCatalog()

    private(set) var products: [CatalogProduct] = []
    private var byVidPid: [UInt32: [CatalogProduct]] = [:]
    private var legacyNames: [UInt32: String] = [:]
    private var legacyCodes: [UInt32: [String]] = [:]

    private init() {
        loadLegacyTable()
        loadBundledCatalog()
    }

    private func makeKey(vid: UInt16, pid: UInt16) -> UInt32 {
        (UInt32(vid) << 16) | UInt32(pid)
    }

    static func normalize(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    private func loadBundledCatalog() {
        let candidateURLs: [URL?] = [
            Bundle.main.url(forResource: "device_catalog", withExtension: "json"),
            Bundle.main.url(forResource: "device_catalog", withExtension: "json", subdirectory: "MiBudsMenuBar_MiBudsMenuBar.bundle"),
            URL(fileURLWithPath: Bundle.main.bundlePath)
                .appendingPathComponent("MiBudsMenuBar_MiBudsMenuBar.bundle/device_catalog.json"),
            URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
                .appendingPathComponent("MiBudsMenuBar_MiBudsMenuBar.bundle/device_catalog.json")
        ]

        guard let url = candidateURLs.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawProducts = json["products"] as? [[String: Any]]
        else {
            return
        }

        for item in rawProducts {
            guard let model = item["model"] as? String,
                  let name = item["name"] as? String,
                  let vidStr = item["vid"] as? String,
                  let pidStr = item["pid"] as? String,
                  let vid = UInt16(vidStr, radix: 16),
                  let pid = UInt16(pidStr, radix: 16)
            else { continue }

            let aliases = (item["aliases"] as? [String]) ?? []
            let extraInfo = item["extra_info"] as? [String: Any]
            let headphoneType = extraInfo?["headphone_type"] as? Int
            var funcs: [CatalogFunction] = []
            if let rawFuncs = item["func_list"] as? [[String: Any]] {
                for f in rawFuncs {
                    if let fid = f["func_id"] as? Int {
                        let ed = (f["extra_data"] as? [String: Any]) ?? [:]
                        funcs.append(CatalogFunction(funcID: fid, extraData: ed))
                    }
                }
            }
            let product = CatalogProduct(
                model: model,
                name: name,
                vid: vid,
                pid: pid,
                aliases: aliases,
                headphoneType: headphoneType,
                functions: funcs
            )
            products.append(product)
            let key = makeKey(vid: vid, pid: pid)
            byVidPid[key, default: []].append(product)
        }
    }

    func models(vid: UInt16, pid: UInt16) -> [CatalogProduct] {
        byVidPid[makeKey(vid: vid, pid: pid)] ?? []
    }

    func models(byName name: String) -> [CatalogProduct] {
        let norm = Self.normalize(name)
        guard !norm.isEmpty else { return [] }
        return products.filter { p in
            if Self.normalize(p.name) == norm { return true }
            return p.aliases.contains { Self.normalize($0) == norm }
        }
    }

    func isKnownDeviceName(_ name: String) -> Bool {
        if !models(byName: name).isEmpty { return true }
        let norm = Self.normalize(name)
        return norm.contains("redmi buds") || norm.contains("xiaomi buds")
            || norm.contains("redmi headphones") || norm.contains("xiaomi openwear")
            || norm.contains("poco pods") || norm.contains("poco buds")
            || norm.contains("airdots")
    }

    func deviceName(vid: UInt16, pid: UInt16) -> String? {
        let key = makeKey(vid: vid, pid: pid)
        if let appModels = byVidPid[key], !appModels.isEmpty {
            let unique = Array(NSOrderedSet(array: appModels.map(\.name))) as? [String] ?? []
            return unique.joined(separator: " / ")
        }
        return legacyNames[key]
    }

    func deviceCodes(vid: UInt16, pid: UInt16) -> [String] {
        let key = makeKey(vid: vid, pid: pid)
        if let codes = legacyCodes[key], !codes.isEmpty { return codes }
        return byVidPid[key]?.map(\.model) ?? []
    }

    private func loadLegacyTable() {
        let xiaomi: [(String, [UInt16], String?)] = [
            ("K73", [20517, 20525], "Xiaomi Buds 3 Pro"),
            ("K73a", [20525], "Xiaomi Buds 3T Pro"),
            ("K75", [20518, 20523], "Xiaomi Buds 3"),
            ("L71", [20533, 20539], "Xiaomi Buds 4 Pro"),
            ("L77", [20532, 20535, 20536], "Redmi Buds 4"),
            ("M75A", [20548, 20549], "Xiaomi Buds 4"),
            ("M79A", [20575, 20576, 20577, 20578, 20585], "Redmi Buds 4 Active"),
            ("N74A", [20607, 20608], "Xiaomi OpenWear Stereo"),
            ("N75", [20609, 20610], "Xiaomi Buds 5"),
            ("N76", [20588, 20589], "Redmi Buds 5 Pro"),
            ("N76G", [20591], "Redmi Buds 5 Pro (Gaming Edition)"),
            ("N77", [20586, 20597, 20615], "Redmi Buds 5"),
            ("N77S", [20629], "Redmi Buds 6S"),
            ("N79", [20616, 20617], "Redmi Buds 6 Active"),
            ("N79A", [20618, 20619, 20620, 20621], "Redmi Buds 6 Lite"),
            ("N79B", [20634, 20635], "Redmi Buds 6 Play"),
            ("O70C", [20720, 20731], "REDMI Headphones Neo"),
            ("O71", [20651, 20652, 20653, 20660], "Xiaomi Buds 5 Pro"),
            ("O71BT", [20653, 20660], "Xiaomi Buds 5 Pro (Bluetooth)"),
            ("O71Wifi", [20651, 20652], "Xiaomi Buds 5 Pro (Wi-Fi)"),
            ("O73", [20661], "Xiaomi Bone Conduction Earphones 2"),
            ("O74", [20664, 20695], "Xiaomi OpenWear Stereo Pro"),
            ("O76", [20637, 20638], "REDMI Buds 6 Pro"),
            ("O76G", [20655], "REDMI Buds 6 Pro (Gaming Edition)"),
            ("O77", [20639, 20640, 20647], "Redmi Buds 6"),
            ("O77S", [20665], "REDMI Buds 7S"),
            ("P75", [20714, 20715], "Xiaomi Buds 6"),
            ("P76", [20707, 20709], "REDMI Buds 8 Pro"),
            ("P79", [20705, 20706], "REDMI Buds 8 Active"),
            ("Q74u", [20699, 20700], "Xiaomi OpenWear Stereo")
        ]
        for (code, pids, family) in xiaomi {
            for pid in pids {
                let key = makeKey(vid: 0x2717, pid: pid)
                legacyCodes[key, default: []].append(code)
                if let family, legacyNames[key] == nil {
                    legacyNames[key] = family
                }
            }
        }
        let others: [(String, UInt16, [UInt16], String?)] = [
            ("L76", 23117, [59918, 59919, 59920], "Redmi Buds 4 Pro"),
            ("K76", 23117, [59907], "Redmi AirDots 3 Pro")
        ]
        for (code, vid, pids, family) in others {
            for pid in pids {
                let key = makeKey(vid: vid, pid: pid)
                legacyCodes[key, default: []].append(code)
                if let family, legacyNames[key] == nil {
                    legacyNames[key] = family
                }
            }
        }
    }
}
