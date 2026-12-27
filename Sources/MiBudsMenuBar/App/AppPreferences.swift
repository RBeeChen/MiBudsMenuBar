import Foundation

enum HomeModule: String, CaseIterable, Identifiable {
    case battery
    case noise
    case latency
    case eq
    case spatial
    case gestures
    case history

    var id: String { rawValue }

    var label: String {
        switch self {
        case .battery: return "電量狀態（左 / 右 / 充電盒）"
        case .noise: return "噪音控制（降噪 / 通透 / 關閉）"
        case .latency: return "遊戲模式（低延遲）"
        case .eq: return "等化器（EQ）"
        case .spatial: return "空間音訊"
        case .gestures: return "手勢設定"
        case .history: return "電池歷史圖表"
        }
    }

    var systemImage: String {
        switch self {
        case .battery: return "battery.100"
        case .noise: return "headphones"
        case .latency: return "gamecontroller"
        case .eq: return "slider.vertical.3"
        case .spatial: return "airpodspro.chargingcase.wireless"
        case .gestures: return "hand.tap"
        case .history: return "chart.xyaxis.line"
        }
    }
}

enum MenuBarDisplayStyle: String, CaseIterable, Identifiable {
    case iconOnly = "icon_only"
    case lowestPercent = "lowest_percent"
    case bothBuds = "both_buds"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .iconOnly: return "僅顯示圖示"
        case .lowestPercent: return "圖示 + 最低耳機電量"
        case .bothBuds: return "圖示 + 左/右電量"
        }
    }
}

struct BatteryHistorySample: Codable, Identifiable, Equatable {
    var id: Double { timestamp }
    let timestamp: Double
    let left: Int?
    let right: Int?
    let chargingCase: Int?
}

/// Purely local UserDefaults persistence. No cloud sync, no network, no Xiaomi servers.
final class AppPreferences: ObservableObject {
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let autoConnect = "mibuds.autoConnect"
        static let pollingInterval = "mibuds.pollingIntervalSeconds"
        static let showNotifications = "mibuds.showNotifications"
        static let menuBarStyle = "mibuds.menuBarStyle"
        static let showOnlyCatalogDevices = "mibuds.showOnlyCatalogDevices"
        static let lastDeviceAddress = "mibuds.lastDeviceAddress"
        static let batteryHistory = "mibuds.batteryHistory"
        static let minimalMode = "mibuds.minimalMode"
        static let enabledModules = "mibuds.enabledModules"
    }

    @Published var minimalMode: Bool {
        didSet { defaults.set(minimalMode, forKey: Keys.minimalMode) }
    }

    @Published var enabledModules: Set<HomeModule> {
        didSet {
            defaults.set(enabledModules.map(\.rawValue), forKey: Keys.enabledModules)
        }
    }

    func isModuleEnabled(_ module: HomeModule) -> Bool {
        enabledModules.contains(module)
    }

    func setModule(_ module: HomeModule, enabled: Bool) {
        if enabled {
            enabledModules.insert(module)
        } else {
            enabledModules.remove(module)
        }
    }

    /// Returns true if a module should be shown (and queried) in the active mode.
    /// Minimal mode keeps ONLY battery and noise control to keep UI simple and save power.
    func effectiveShow(_ module: HomeModule) -> Bool {
        if minimalMode {
            return module == .battery || module == .noise
        }
        return enabledModules.contains(module)
    }

    @Published var autoConnect: Bool {
        didSet { defaults.set(autoConnect, forKey: Keys.autoConnect) }
    }

    @Published var pollingIntervalSeconds: Double {
        didSet { defaults.set(pollingIntervalSeconds, forKey: Keys.pollingInterval) }
    }

    @Published var showNotifications: Bool {
        didSet { defaults.set(showNotifications, forKey: Keys.showNotifications) }
    }

    @Published var menuBarStyle: MenuBarDisplayStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: Keys.menuBarStyle) }
    }

    @Published var showOnlyCatalogDevices: Bool {
        didSet { defaults.set(showOnlyCatalogDevices, forKey: Keys.showOnlyCatalogDevices) }
    }

    @Published var lastDeviceAddress: String? {
        didSet { defaults.set(lastDeviceAddress, forKey: Keys.lastDeviceAddress) }
    }

    @Published private(set) var batteryHistory: [BatteryHistorySample] = []

    init() {
        autoConnect = defaults.object(forKey: Keys.autoConnect) as? Bool ?? true
        let savedInterval = defaults.double(forKey: Keys.pollingInterval)
        pollingIntervalSeconds = savedInterval >= 10 ? savedInterval : 30
        showNotifications = defaults.object(forKey: Keys.showNotifications) as? Bool ?? true
        menuBarStyle = MenuBarDisplayStyle(rawValue: defaults.string(forKey: Keys.menuBarStyle) ?? "") ?? .lowestPercent
        showOnlyCatalogDevices = defaults.object(forKey: Keys.showOnlyCatalogDevices) as? Bool ?? false
        lastDeviceAddress = defaults.string(forKey: Keys.lastDeviceAddress)
        minimalMode = defaults.object(forKey: Keys.minimalMode) as? Bool ?? false
        if let saved = defaults.array(forKey: Keys.enabledModules) as? [String] {
            let parsed = saved.compactMap { HomeModule(rawValue: $0) }
            enabledModules = Set(parsed)
        } else {
            // Default: all supported modules automatically checked.
            enabledModules = Set(HomeModule.allCases)
        }
        loadHistory()
    }

    func recordBattery(_ status: BatteryStatus) {
        guard effectiveShow(.history) else { return }
        let now = Date().timeIntervalSince1970
        let sample = BatteryHistorySample(
            timestamp: now,
            left: status.left?.percent,
            right: status.right?.percent,
            chargingCase: status.chargingCase?.percent
        )
        if let last = batteryHistory.last {
            let sameValues = last.left == sample.left && last.right == sample.right && last.chargingCase == sample.chargingCase
            if sameValues && (now - last.timestamp) < 120 {
                return
            }
        }
        batteryHistory.append(sample)
        let cutoff = now - 7 * 24 * 3600
        batteryHistory.removeAll { $0.timestamp < cutoff }
        if batteryHistory.count > 1000 {
            batteryHistory.removeFirst(batteryHistory.count - 1000)
        }
        saveHistory()
    }

    func clearBatteryHistory() {
        batteryHistory.removeAll()
        defaults.removeObject(forKey: Keys.batteryHistory)
    }

    private func loadHistory() {
        guard let data = defaults.data(forKey: Keys.batteryHistory),
              let decoded = try? JSONDecoder().decode([BatteryHistorySample].self, from: data)
        else { return }
        let cutoff = Date().timeIntervalSince1970 - 7 * 24 * 3600
        batteryHistory = decoded.filter { $0.timestamp >= cutoff }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(batteryHistory) {
            defaults.set(data, forKey: Keys.batteryHistory)
        }
    }
}
