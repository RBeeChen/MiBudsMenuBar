import Foundation
import IOBluetooth
import Combine

struct PairedDeviceInfo: Identifiable, Equatable {
    let address: String
    let name: String
    let isSystemConnected: Bool
    let isRecognizedInCatalog: Bool

    var id: String { address }
}

/// Central offline state manager bridging IOBluetoothSession and SwiftUI menu bar interface.
@MainActor
final class BudsManager: ObservableObject {
    @Published var pairedDevices: [PairedDeviceInfo] = []
    @Published var selectedAddress: String?
    @Published var phase: ConnectionPhase = .disconnected
    @Published var statusMessage: String = "尚未連線"
    @Published var errorMessage: String?
    @Published var resolvedService: ResolvedRFCOMMService?

    @Published var identity: DeviceIdentity?
    @Published var capabilities: DeviceCapabilities = .empty
    @Published var battery: BatteryStatus?
    @Published var lastBatteryUpdated: Date?

    @Published var noiseState: NoiseState?
    @Published var noiseBusy = false
    @Published var noiseError: String?
    @Published var noisePendingMode: NoiseMode?
    @Published var noisePendingLevel: Int?
    @Published var noisePendingAdaptive = false
    @Published var noiseLastManualANC: Int?

    @Published var lowLatencyEnabled: Bool?
    @Published var latencyBusy = false
    @Published var latencyError: String?

    @Published var eqState = EqState()
    @Published var eqBusy = false
    @Published var eqError: String?

    @Published var gestures: [Int: GestureAssignment] = [:]
    @Published var gestureBusy = false
    @Published var gestureError: String?

    @Published var spatialState = SpatialState()
    @Published var spatialBusy = false
    @Published var spatialError: String?

    @Published var debugLogs: [String] = []

    let preferences: AppPreferences
    private let session = BluetoothSession()
    private let workerQueue = DispatchQueue(label: "org.opensource.mibuds.worker", qos: .userInitiated)
    private var pollTimer: Timer?
    private var identityCounter: UInt8 = 0x0B
    private var connectNotification: IOBluetoothUserNotification?

    init(preferences: AppPreferences) {
        self.preferences = preferences
        wireSessionCallbacks()
        refreshPairedDevices()

        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(handleAnyDeviceConnect(_:device:)))

        if preferences.autoConnect {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.autoConnectIfPossible()
            }
        }
    }

    @objc private func handleAnyDeviceConnect(_ notification: IOBluetoothUserNotification!, device: IOBluetoothDevice!) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPairedDevices()
            if self.preferences.autoConnect, self.phase == .disconnected {
                self.autoConnectIfPossible()
            }
        }
    }

    private func wireSessionCallbacks() {
        session.onLog = { [weak self] line in
            DispatchQueue.main.async {
                self?.appendLog(line)
            }
        }

        session.onPhaseChanged = { [weak self] newPhase, detail in
            DispatchQueue.main.async {
                guard let self else { return }
                self.phase = newPhase
                if let detail { self.statusMessage = detail }
                if newPhase == .failed {
                    self.errorMessage = detail
                } else if newPhase == .ready {
                    self.errorMessage = nil
                    self.resolvedService = self.session.resolvedService
                }
            }
        }

        session.onAuthenticated = { [weak self] service in
            DispatchQueue.main.async {
                guard let self else { return }
                self.resolvedService = service
                self.statusMessage = "已連線並完成驗證"
                self.updateCapabilities()
                self.requestBatteryAndIdentity()
                self.startPolling()
                self.readAllSupportedFeatures()
                if self.preferences.showNotifications {
                    let devName = self.selectedDeviceName
                    LocalNotifier.post(title: "MiBuds 已連線", body: "\(devName) 已透過本機藍牙安全連線。")
                }
            }
        }

        session.onDisconnected = { [weak self] reason in
            DispatchQueue.main.async {
                guard let self else { return }
                self.stopPolling()
                self.resolvedService = nil
                if let reason, !reason.isEmpty {
                    self.errorMessage = reason
                    self.statusMessage = reason
                } else {
                    self.statusMessage = "已中斷連線"
                }
                self.noiseState = nil
                self.noisePendingMode = nil
                self.noisePendingLevel = nil
                self.noisePendingAdaptive = false
                self.noiseLastManualANC = nil
                self.lowLatencyEnabled = nil
                self.eqState = EqState()
                self.gestures = [:]
                self.spatialState = SpatialState()
            }
        }

        session.onIdentity = { [weak self] id in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.identity != id {
                    self.identity = id
                    self.appendLog("裝置識別：\(id.describe()) FW: \(id.firmwareVersion ?? "未知")")
                    self.updateCapabilities()
                    self.readAllSupportedFeatures()
                }
            }
        }

        session.onBattery = { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.battery = status
                self.lastBatteryUpdated = Date()
                if status.hasAnyReading {
                    self.preferences.recordBattery(status)
                }
            }
        }

        session.onNoiseState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                var merged = state
                merged.wear = self.noiseState?.wear
                merged.adaptive = self.noiseState?.adaptive
                self.noiseState = merged
                self.rememberManualANCIfApplicable(state)
                self.appendLog("[Noise] 通知 mode=\(state.mode) level=\(state.level.map(String.init) ?? "nil")")
            }
        }

        session.onNoiseAux = { [weak self] wear, adaptive in
            DispatchQueue.main.async {
                guard let self else { return }
                var current = self.noiseState ?? NoiseState(mode: 0)
                if let wear { current.wear = wear }
                if let adaptive { current.adaptive = adaptive }
                self.noiseState = current
            }
        }

        session.onLatencyState = { [weak self] enabled in
            DispatchQueue.main.async {
                self?.lowLatencyEnabled = enabled
            }
        }

        session.onEqProfile = { [weak self] profile in
            DispatchQueue.main.async {
                self?.eqState.profile = profile
            }
        }

        session.onEqCustom = { [weak self] custom in
            DispatchQueue.main.async {
                self?.eqState.custom = custom
            }
        }

        session.onGestures = { [weak self] updated in
            DispatchQueue.main.async {
                guard let self else { return }
                for (k, v) in updated {
                    self.gestures[k] = v
                }
            }
        }

        session.onSpatialRecords = { [weak self] records in
            DispatchQueue.main.async {
                self?.applySpatialRecords(records)
            }
        }
    }

    var selectedDeviceName: String {
        if let name = identity?.modelName, !name.isEmpty { return name }
        if let addr = selectedAddress, let dev = pairedDevices.first(where: { $0.address == addr }) {
            return dev.name
        }
        return "Xiaomi / Redmi 耳機"
    }

    var menuBarTitle: String {
        guard phase == .ready, let b = battery else { return "" }
        switch preferences.menuBarStyle {
        case .iconOnly:
            return ""
        case .lowestPercent:
            let levels = [b.left?.percent, b.right?.percent].compactMap { $0 }
            guard let minVal = levels.min() else { return "" }
            return "\(minVal)%"
        case .bothBuds:
            let l = b.left.map { "\($0.percent)" } ?? "--"
            let r = b.right.map { "\($0.percent)" } ?? "--"
            return "L\(l) R\(r)"
        }
    }

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        debugLogs.append(line)
        if debugLogs.count > 200 {
            debugLogs.removeFirst(debugLogs.count - 200)
        }
    }

    func clearLogs() {
        debugLogs.removeAll()
    }

    // MARK: - Discovery & Connection

    func refreshPairedDevices() {
        guard let rawDevices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            pairedDevices = []
            return
        }
        var items: [PairedDeviceInfo] = []
        for dev in rawDevices {
            guard let addr = dev.addressString else { continue }
            let name = (dev.name?.isEmpty == false ? dev.name! : addr)
            let recognized = DeviceCatalog.shared.isKnownDeviceName(name)
            items.append(PairedDeviceInfo(
                address: addr,
                name: name,
                isSystemConnected: dev.isConnected(),
                isRecognizedInCatalog: recognized
            ))
        }
        items.sort { lhs, rhs in
            if lhs.isSystemConnected != rhs.isSystemConnected { return lhs.isSystemConnected }
            if lhs.isRecognizedInCatalog != rhs.isRecognizedInCatalog { return lhs.isRecognizedInCatalog }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        pairedDevices = items

        if selectedAddress == nil {
            if let last = preferences.lastDeviceAddress, items.contains(where: { $0.address == last }) {
                selectedAddress = last
            } else if let connectedKnown = items.first(where: { $0.isSystemConnected && $0.isRecognizedInCatalog }) {
                selectedAddress = connectedKnown.address
            } else if let known = items.first(where: { $0.isRecognizedInCatalog }) {
                selectedAddress = known.address
            } else {
                selectedAddress = items.first?.address
            }
        }
    }

    private func autoConnectIfPossible() {
        refreshPairedDevices()
        guard let addr = preferences.lastDeviceAddress ?? pairedDevices.first(where: { $0.isSystemConnected && $0.isRecognizedInCatalog })?.address,
              let info = pairedDevices.first(where: { $0.address == addr }),
              info.isSystemConnected
        else { return }
        connect(address: addr)
    }

    func connect(address: String? = nil) {
        refreshPairedDevices()
        let targetAddr = address ?? selectedAddress
        guard let addr = targetAddr,
              let dev = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first(where: { $0.addressString == addr })
        else {
            errorMessage = "找不到選定的已配對藍牙裝置。請先在系統設定中配對並連線耳機。"
            statusMessage = "找不到裝置"
            return
        }
        selectedAddress = addr
        preferences.lastDeviceAddress = addr
        errorMessage = nil
        identity = nil
        battery = nil
        capabilities = DeviceCapabilities.resolve(deviceName: dev.name ?? "", identity: nil)
        session.connect(to: dev)
    }

    func disconnect() {
        stopPolling()
        session.disconnect(reason: "已手動中斷連線。", notify: false)
        phase = .disconnected
        statusMessage = "已中斷連線"
        errorMessage = nil
        noiseState = nil
        noisePendingMode = nil
        noisePendingLevel = nil
        noisePendingAdaptive = false
        noiseLastManualANC = nil
        lowLatencyEnabled = nil
        eqState = EqState()
        gestures = [:]
        spatialState = SpatialState()
    }

    func updateCapabilities() {
        let name = session.activeDevice?.name ?? selectedDeviceName
        capabilities = DeviceCapabilities.resolve(deviceName: name, identity: identity)
    }

    // MARK: - Polling & Battery / Identity

    private func startPolling() {
        stopPolling()
        let interval = max(10, preferences.pollingIntervalSeconds)
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.requestBatteryAndIdentity()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func restartPolling() {
        if phase == .ready {
            startPolling()
        }
    }

    func requestBatteryAndIdentity() {
        guard phase == .ready else { return }
        identityCounter = identityCounter &+ 1
        if identityCounter == 0x90 { identityCounter = 0x91 }
        session.sendRaw(RcspCodec.buildIdentityRequest(counter: identityCounter))
    }

    func readAllSupportedFeatures() {
        guard phase == .ready else { return }
        if capabilities.supports(.noise) && preferences.effectiveShow(.noise) { refreshNoise() }
        if capabilities.supports(.latency) && preferences.effectiveShow(.latency) { refreshLatency() }
        if capabilities.supports(.eq) && preferences.effectiveShow(.eq) { refreshEq() }
        if capabilities.supports(.gestures) && preferences.effectiveShow(.gestures) { refreshGestures() }
        if capabilities.supports(.spatial) && preferences.effectiveShow(.spatial) { refreshSpatial() }
    }

    func refreshModuleIfEnabled(_ module: HomeModule) {
        guard phase == .ready, preferences.effectiveShow(module) else { return }
        switch module {
        case .battery: requestBatteryAndIdentity()
        case .noise: if capabilities.supports(.noise) && noiseState == nil { refreshNoise() }
        case .latency: if capabilities.supports(.latency) && lowLatencyEnabled == nil { refreshLatency() }
        case .eq: if capabilities.supports(.eq) && eqState.profile == nil { refreshEq() }
        case .spatial: if capabilities.supports(.spatial) && spatialState.spatialEnabled == nil { refreshSpatial() }
        case .gestures: if capabilities.supports(.gestures) && gestures.isEmpty { refreshGestures() }
        case .history: break
        }
    }

    // MARK: - Noise Control

    private func rememberManualANCIfApplicable(_ state: NoiseState) {
        guard state.mode == NoiseMode.anc.rawValue, let lvl = state.level else { return }
        let regular = capabilities.noise.sliderLevels(for: .anc)
        if regular.contains(lvl) {
            noiseLastManualANC = lvl
        }
    }

    func refreshNoise() {
        guard phase == .ready, capabilities.supports(.noise) else { return }
        let caps = capabilities.noise
        let transport = session.configTransport
        let gen = transport.generation
        noiseBusy = true
        noiseError = nil
        noisePendingMode = nil
        noisePendingLevel = nil
        noisePendingAdaptive = false
        appendLog("[Noise] 開始讀取目前噪音控制狀態…")

        workerQueue.async { [weak self] in
            do {
                let data = try transport.exchange(
                    opcode: 0xF3,
                    builder: { NoiseProtocol.buildRead(counter: $0, configID: NoiseProtocol.configNoise) },
                    timeout: 2.5,
                    session: gen,
                    configID: NoiseProtocol.configNoise,
                    namespace: "noise"
                )
                var state = try NoiseProtocol.parseNoiseState(data)

                if let wearData = try? transport.exchange(
                    opcode: 0xF3,
                    builder: { NoiseProtocol.buildRead(counter: $0, configID: NoiseProtocol.configWear) },
                    timeout: 0.6,
                    session: gen,
                    configID: NoiseProtocol.configWear,
                    namespace: "noise"
                ), let wearVal = try? parseConfigRecords(wearData)[NoiseProtocol.configWear], wearVal.count == 1 {
                    state.wear = wearVal[wearVal.startIndex]
                }

                if caps.adaptiveTransport == .switchToggle,
                   let adapData = try? transport.exchange(
                    opcode: 0xF3,
                    builder: { NoiseProtocol.buildRead(counter: $0, configID: NoiseProtocol.configAdaptive) },
                    timeout: 0.6,
                    session: gen,
                    configID: NoiseProtocol.configAdaptive,
                    namespace: "noise"
                ), let adap = try? NoiseProtocol.parseAdaptiveState(adapData) {
                    state.adaptive = adap
                }

                DispatchQueue.main.async {
                    guard let self else { return }
                    self.noiseState = state
                    self.rememberManualANCIfApplicable(state)
                    self.noiseBusy = false
                    self.appendLog("[Noise] 已讀取 mode=\(state.mode) level=\(state.level.map(String.init) ?? "nil") adaptive=\(state.adaptive.map(String.init) ?? "nil") wear=\(state.wear.map { String(format: "0x%02X", $0) } ?? "nil")")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.noiseError = error.localizedDescription
                    self?.noiseBusy = false
                    self?.appendLog("[Noise] 讀取失敗：\(error.localizedDescription)")
                }
            }
        }
    }

    func setNoise(mode: NoiseMode, level: Int? = nil) {
        guard phase == .ready, capabilities.supports(.noise) else { return }
        let caps = capabilities.noise
        guard caps.modes.contains(mode) else {
            noiseError = "此耳機型號不支援「\(mode.label)」模式。"
            return
        }
        if let level, !caps.levels(for: mode).contains(level) {
            noiseError = "此耳機型號不支援該等級。"
            return
        }
        if let reason = NoiseProtocol.wearRequirement(capabilities: caps, wear: noiseState?.wear, mode: mode) {
            noiseError = reason
            appendLog("[Noise] 佩戴檢查阻擋切換：\(reason)")
            return
        }
        let transport = session.configTransport
        let gen = transport.generation
        noiseBusy = true
        noiseError = nil
        noisePendingMode = mode
        noisePendingLevel = level
        noisePendingAdaptive = false
        appendLog("[Noise] 切換至 mode=\(mode.label)(\(mode.rawValue)) level=\(level.map(String.init) ?? "default")")

        workerQueue.async { [weak self] in
            do {
                let outcome: (confirmed: Bool, actual: NoiseState?) = try transport.withTransaction {
                    let rev = transport.revision
                    if let level {
                        _ = try transport.exchange(
                            opcode: 0xF2,
                            builder: { NoiseProtocol.buildLevel(counter: $0, mode: mode, level: level) },
                            timeout: 2.0,
                            session: gen,
                            configID: nil,
                            namespace: "noise"
                        )
                    } else {
                        _ = try transport.exchange(
                            opcode: 0x08,
                            builder: { NoiseProtocol.buildMode(counter: $0, mode: mode) },
                            timeout: 2.0,
                            session: gen,
                            configID: nil,
                            namespace: "noise"
                        )
                    }
                    let result = try transport.confirm(
                        configID: NoiseProtocol.configNoise,
                        parser: { try NoiseProtocol.parseNoiseState($0) },
                        read: { remaining in
                            let raw = try transport.exchange(
                                opcode: 0xF3,
                                builder: { NoiseProtocol.buildRead(counter: $0) },
                                timeout: remaining,
                                session: gen,
                                configID: NoiseProtocol.configNoise,
                                namespace: "noise"
                            )
                            return try NoiseProtocol.parseNoiseState(raw)
                        },
                        matches: { st in
                            st.mode == mode.rawValue && (level == nil || st.level == level)
                        },
                        timeout: 2.5,
                        session: gen,
                        initialRevision: rev,
                        namespace: "noise"
                    )
                    return result
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let actual = outcome.actual {
                        var merged = actual
                        merged.wear = self.noiseState?.wear
                        merged.adaptive = self.noiseState?.adaptive
                        self.noiseState = merged
                        self.rememberManualANCIfApplicable(merged)
                    }
                    if !outcome.confirmed {
                        self.noiseError = "耳機未確認「\(mode.label)」切換，請點擊重試。"
                        self.appendLog("[Noise] 未確認切換 mode=\(mode.rawValue) level=\(level.map(String.init) ?? "default")")
                    } else {
                        self.appendLog("[Noise] 已確認 mode=\(outcome.actual?.mode ?? mode.rawValue) level=\(outcome.actual?.level.map(String.init) ?? "nil")")
                    }
                    self.noisePendingMode = nil
                    self.noisePendingLevel = nil
                    self.noiseBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.noiseError = error.localizedDescription
                    self?.noisePendingMode = nil
                    self?.noisePendingLevel = nil
                    self?.noiseBusy = false
                    self?.appendLog("[Noise] 切換失敗：\(error.localizedDescription)")
                }
            }
        }
    }

    func toggleSpecialANCLevel(_ level: Int) {
        let caps = capabilities.noise
        guard caps.specialLevels(for: .anc).contains(level) else { return }
        if noiseState?.mode == NoiseMode.anc.rawValue && noiseState?.level == level {
            let regular = caps.sliderLevels(for: .anc)
            guard let fallback = (noiseLastManualANC.flatMap { regular.contains($0) ? $0 : nil }) ?? regular.first else {
                return
            }
            setNoise(mode: .anc, level: fallback)
        } else {
            setNoise(mode: .anc, level: level)
        }
    }

    func setAdaptiveNoise(_ enabled: Bool) {
        guard phase == .ready, capabilities.noise.adaptiveTransport == .switchToggle else { return }
        let transport = session.configTransport
        let gen = transport.generation
        noiseBusy = true
        noiseError = nil
        noisePendingMode = nil
        noisePendingLevel = nil
        noisePendingAdaptive = true
        appendLog("[Noise] 切換自適應降噪 -> \(enabled)")

        workerQueue.async { [weak self] in
            do {
                let confirmed = try transport.withTransaction {
                    let rev = transport.revision
                    _ = try transport.exchange(
                        opcode: 0xF2,
                        builder: { NoiseProtocol.buildAdaptiveWrite(counter: $0, enabled: enabled) },
                        timeout: 2.0,
                        session: gen,
                        configID: NoiseProtocol.configAdaptive,
                        namespace: "noise"
                    )
                    return try transport.confirm(
                        configID: NoiseProtocol.configAdaptive,
                        parser: { try NoiseProtocol.parseAdaptiveState($0) },
                        read: { remaining in
                            let raw = try transport.exchange(
                                opcode: 0xF3,
                                builder: { NoiseProtocol.buildRead(counter: $0, configID: NoiseProtocol.configAdaptive) },
                                timeout: remaining,
                                session: gen,
                                configID: NoiseProtocol.configAdaptive,
                                namespace: "noise"
                            )
                            return try NoiseProtocol.parseAdaptiveState(raw)
                        },
                        matches: { $0 == enabled },
                        timeout: 2.5,
                        session: gen,
                        initialRevision: rev,
                        namespace: "noise"
                    )
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let actual = confirmed.actual {
                        var st = self.noiseState ?? NoiseState(mode: 1)
                        st.adaptive = actual
                        self.noiseState = st
                    }
                    if !confirmed.confirmed {
                        self.noiseError = "耳機未確認自適應降噪設定。"
                    }
                    self.noisePendingAdaptive = false
                    self.noiseBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.noiseError = error.localizedDescription
                    self?.noisePendingAdaptive = false
                    self?.noiseBusy = false
                    self?.appendLog("[Noise] 自適應降噪失敗：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Low Latency / Game Mode

    func refreshLatency() {
        guard phase == .ready, capabilities.supports(.latency) else { return }
        let transport = session.configTransport
        let gen = transport.generation
        latencyBusy = true
        latencyError = nil

        workerQueue.async { [weak self] in
            do {
                let raw = try transport.exchange(
                    opcode: 0xF3,
                    builder: { LatencyProtocol.buildRead(counter: $0) },
                    timeout: 3.0,
                    session: gen,
                    configID: LatencyProtocol.configID,
                    namespace: "latency"
                )
                let enabled = try LatencyProtocol.parseState(raw)
                DispatchQueue.main.async {
                    self?.lowLatencyEnabled = enabled
                    self?.latencyBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.latencyError = error.localizedDescription
                    self?.latencyBusy = false
                }
            }
        }
    }

    func setLowLatency(_ enabled: Bool) {
        guard phase == .ready, capabilities.supports(.latency) else { return }
        let transport = session.configTransport
        let gen = transport.generation
        latencyBusy = true
        latencyError = nil

        workerQueue.async { [weak self] in
            do {
                let result = try transport.withTransaction {
                    let rev = transport.revision
                    _ = try transport.exchange(
                        opcode: 0xF2,
                        builder: { LatencyProtocol.buildWrite(counter: $0, enabled: enabled) },
                        timeout: 3.0,
                        session: gen,
                        configID: LatencyProtocol.configID,
                        namespace: "latency"
                    )
                    return try transport.confirm(
                        configID: LatencyProtocol.configID,
                        parser: { try LatencyProtocol.parseState($0) },
                        read: { remaining in
                            let raw = try transport.exchange(
                                opcode: 0xF3,
                                builder: { LatencyProtocol.buildRead(counter: $0) },
                                timeout: remaining,
                                session: gen,
                                configID: LatencyProtocol.configID,
                                namespace: "latency"
                            )
                            return try LatencyProtocol.parseState(raw)
                        },
                        matches: { $0 == enabled },
                        timeout: 3.0,
                        session: gen,
                        initialRevision: rev,
                        namespace: "latency"
                    )
                }
                DispatchQueue.main.async {
                    if let actual = result.actual {
                        self?.lowLatencyEnabled = actual
                    }
                    if !result.confirmed {
                        self?.latencyError = "裝置未確認遊戲模式變更。"
                    }
                    self?.latencyBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.latencyError = error.localizedDescription
                    self?.latencyBusy = false
                }
            }
        }
    }

    // MARK: - Equalizer (including Custom EQ when reported in catalog)

    func refreshEq() {
        guard phase == .ready, capabilities.supports(.eq) else { return }
        let supportsCustom = capabilities.supports(.customEQ)
        let transport = session.configTransport
        let gen = transport.generation
        eqBusy = true
        eqError = nil

        workerQueue.async { [weak self] in
            do {
                let profileRaw = try transport.exchange(
                    opcode: 0xF3,
                    builder: { EqualizerProtocol.buildRead(counter: $0, configID: EqualizerProtocol.configProfile) },
                    timeout: 2.5,
                    session: gen,
                    configID: EqualizerProtocol.configProfile,
                    namespace: "eq"
                )
                let profile = try EqualizerProtocol.parseProfile(profileRaw)
                var custom: CustomEq?
                if supportsCustom,
                   let customRaw = try? transport.exchange(
                    opcode: 0xF3,
                    builder: { EqualizerProtocol.buildRead(counter: $0, configID: EqualizerProtocol.configCustom) },
                    timeout: 2.5,
                    session: gen,
                    configID: EqualizerProtocol.configCustom,
                    namespace: "eq"
                ) {
                    custom = try? EqualizerProtocol.parseCustomEq(customRaw)
                }
                DispatchQueue.main.async {
                    self?.eqState = EqState(profile: profile, custom: custom ?? self?.eqState.custom)
                    self?.eqBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.eqError = error.localizedDescription
                    self?.eqBusy = false
                }
            }
        }
    }

    func setEqProfile(_ profile: Int) {
        guard phase == .ready, capabilities.supports(.eq), capabilities.profiles.contains(profile) else { return }
        let transport = session.configTransport
        let gen = transport.generation
        eqBusy = true
        eqError = nil

        workerQueue.async { [weak self] in
            do {
                let result = try transport.withTransaction {
                    let rev = transport.revision
                    _ = try transport.exchange(
                        opcode: 0xF2,
                        builder: { try EqualizerProtocol.buildProfileWrite(counter: $0, profile: profile) },
                        timeout: 2.5,
                        session: gen,
                        configID: EqualizerProtocol.configProfile,
                        namespace: "eq"
                    )
                    return try transport.confirm(
                        configID: EqualizerProtocol.configProfile,
                        parser: { try EqualizerProtocol.parseProfile($0) },
                        read: { remaining in
                            let raw = try transport.exchange(
                                opcode: 0xF3,
                                builder: { EqualizerProtocol.buildRead(counter: $0, configID: EqualizerProtocol.configProfile) },
                                timeout: remaining,
                                session: gen,
                                configID: EqualizerProtocol.configProfile,
                                namespace: "eq"
                            )
                            return try EqualizerProtocol.parseProfile(raw)
                        },
                        matches: { $0 == profile },
                        timeout: 2.5,
                        session: gen,
                        initialRevision: rev,
                        namespace: "eq"
                    )
                }
                DispatchQueue.main.async {
                    if let actual = result.actual {
                        self?.eqState.profile = actual
                    }
                    if !result.confirmed {
                        self?.eqError = "裝置未確認所選的等化器設定檔。"
                    }
                    self?.eqBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.eqError = error.localizedDescription
                    self?.eqBusy = false
                }
            }
        }
    }

    func applyCustomEq(bands: [EqBand], bound: Int, preview: Bool) {
        guard phase == .ready, capabilities.supports(.customEQ) else { return }
        let transport = session.configTransport
        let gen = transport.generation
        eqBusy = !preview
        eqError = nil

        workerQueue.async { [weak self] in
            do {
                _ = try transport.exchange(
                    opcode: 0xF2,
                    builder: { try EqualizerProtocol.buildCustomEqWrite(counter: $0, bands: bands, bound: bound, preview: preview) },
                    timeout: 2.5,
                    session: gen,
                    configID: EqualizerProtocol.configCustom,
                    namespace: "eq"
                )
                DispatchQueue.main.async {
                    self?.eqBusy = false
                    if !preview {
                        self?.eqState.custom?.bands = bands
                        self?.eqState.profile = 10
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.eqError = error.localizedDescription
                    self?.eqBusy = false
                }
            }
        }
    }

    func resetCustomEq() {
        guard phase == .ready, capabilities.supports(.customEQ) else { return }
        let transport = session.configTransport
        let gen = transport.generation
        eqBusy = true
        eqError = nil

        workerQueue.async { [weak self] in
            do {
                _ = try transport.exchange(
                    opcode: 0xF2,
                    builder: { try EqualizerProtocol.buildReset(counter: $0) },
                    timeout: 2.5,
                    session: gen,
                    configID: EqualizerProtocol.configCustom,
                    namespace: "eq"
                )
                DispatchQueue.main.async {
                    self?.eqBusy = false
                    self?.refreshEq()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.eqError = error.localizedDescription
                    self?.eqBusy = false
                }
            }
        }
    }

    // MARK: - Gestures

    func refreshGestures() {
        guard phase == .ready, capabilities.supports(.gestures) else { return }
        let configsNeeded = Array(Set(capabilities.gestures.keys.map { GestureProtocol.configID(for: $0) })).sorted()
        guard !configsNeeded.isEmpty else { return }
        let transport = session.configTransport
        let gen = transport.generation
        gestureBusy = true
        gestureError = nil

        workerQueue.async { [weak self] in
            var merged: [Int: GestureAssignment] = [:]
            var lastError: Error?
            for cfg in configsNeeded {
                do {
                    let raw = try transport.exchange(
                        opcode: 0xF3,
                        builder: { GestureProtocol.buildRead(counter: $0, configID: cfg) },
                        timeout: 2.5,
                        session: gen,
                        configID: cfg,
                        namespace: "gesture"
                    )
                    let parsed = try GestureProtocol.parseRecords(raw, physical: true)
                    for (k, v) in parsed { merged[k] = v }
                } catch {
                    lastError = error
                }
            }
            DispatchQueue.main.async {
                if !merged.isEmpty {
                    self?.gestures = merged
                }
                if let err = lastError, merged.isEmpty {
                    self?.gestureError = err.localizedDescription
                }
                self?.gestureBusy = false
            }
        }
    }

    func setGestureAssignment(gesture: Int, side: GestureSide, action: Int) {
        guard phase == .ready, capabilities.supports(.gestures) else { return }
        let cfg = GestureProtocol.configID(for: gesture)
        let transport = session.configTransport
        let gen = transport.generation
        gestureBusy = true
        gestureError = nil

        workerQueue.async { [weak self] in
            do {
                let result = try transport.withTransaction {
                    let rev = transport.revision
                    _ = try transport.exchange(
                        opcode: 0xF2,
                        builder: { try GestureProtocol.buildAssignment(counter: $0, gesture: gesture, side: side, action: action) },
                        timeout: 2.5,
                        session: gen,
                        configID: cfg,
                        namespace: "gesture"
                    )
                    return try transport.confirm(
                        configID: cfg,
                        parser: { try GestureProtocol.parseRecords($0, physical: true) },
                        read: { remaining in
                            let raw = try transport.exchange(
                                opcode: 0xF3,
                                builder: { GestureProtocol.buildRead(counter: $0, configID: cfg) },
                                timeout: remaining,
                                session: gen,
                                configID: cfg,
                                namespace: "gesture"
                            )
                            return try GestureProtocol.parseRecords(raw, physical: true)
                        },
                        matches: { map in
                            guard let pair = map[gesture] else { return false }
                            switch side {
                            case .left: return pair.left == action
                            case .right: return pair.right == action
                            case .common: return pair.left == action
                            }
                        },
                        timeout: 2.5,
                        session: gen,
                        initialRevision: rev,
                        namespace: "gesture"
                    )
                }
                DispatchQueue.main.async {
                    if let actual = result.actual {
                        for (k, v) in actual { self?.gestures[k] = v }
                    }
                    if !result.confirmed {
                        self?.gestureError = "耳機未確認手勢指派變更。"
                    }
                    self?.gestureBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.gestureError = error.localizedDescription
                    self?.gestureBusy = false
                }
            }
        }
    }

    // MARK: - Spatial Audio

    private func applySpatialRecords(_ records: [UInt16: Data]) {
        if let raw = records[SpatialProtocol.configSpatialRead],
           let parsed = SpatialProtocol.parseSpatialRecord(raw) {
            spatialState.spatialEnabled = parsed.enabled
            spatialState.preference = parsed.preference
            spatialState.headTracking = parsed.headTracking
            spatialState.virtualSurround = parsed.virtualSurround
        }
        if let raw = records[SpatialProtocol.configDolbyMode], raw.count == 1 {
            spatialState.audioMode = Int(raw[raw.startIndex])
        }
        if let raw = records[SpatialProtocol.configSceneRendering], !raw.isEmpty {
            let bytes = Array(raw)
            spatialState.sceneEnabled = bytes[0] == 1
            spatialState.scene = bytes.count > 1 ? Int(bytes[1]) : 255
        }
        if let raw = records[SpatialProtocol.configNotifySound], raw.count == 1, raw[raw.startIndex] <= 1 {
            spatialState.notifySound = raw[raw.startIndex] == 1
        }
        if let raw = records[SpatialProtocol.configLegacyVirtualSurround], raw.count == 1, raw[raw.startIndex] <= 1 {
            spatialState.legacyVirtualSurround = raw[raw.startIndex] == 1
        }
        if let raw = records[SpatialProtocol.configBluetoothInfo] {
            spatialState.aptx96k = SpatialProtocol.parseBluetoothInfo96k(raw)
        }
    }

    func refreshSpatial() {
        let caps = capabilities.spatial
        guard phase == .ready, caps.isSupported else { return }
        let transport = session.configTransport
        let gen = transport.generation
        spatialBusy = true
        spatialError = nil

        var configs: [UInt16] = []
        if caps.spatial { configs.append(SpatialProtocol.configSpatialRead) }
        if caps.hasAudioModeSelector { configs.append(SpatialProtocol.configDolbyMode) }
        if caps.hasScenes { configs.append(SpatialProtocol.configSceneRendering) }
        if caps.notifySound { configs.append(SpatialProtocol.configNotifySound) }
        if caps.legacyVirtualSurround { configs.append(SpatialProtocol.configLegacyVirtualSurround) }
        if caps.checkAptx96k { configs.append(SpatialProtocol.configBluetoothInfo) }

        workerQueue.async { [weak self] in
            var collected: [UInt16: Data] = [:]
            for cfg in configs {
                if let raw = try? transport.exchange(
                    opcode: 0xF3,
                    builder: { SpatialProtocol.buildRead(counter: $0, configID: cfg) },
                    timeout: 2.0,
                    session: gen,
                    configID: cfg,
                    namespace: "spatial"
                ), let records = try? parseConfigRecords(raw), let val = records[cfg] {
                    collected[cfg] = val
                }
            }
            DispatchQueue.main.async {
                self?.applySpatialRecords(collected)
                self?.spatialBusy = false
            }
        }
    }

    func writeSpatial(enabled: Bool, preference: Int? = nil, headTracking: Bool? = nil, virtualSurround: Bool? = nil) {
        guard phase == .ready, capabilities.spatial.spatial else { return }
        if enabled && spatialState.aptx96k == true {
            spatialError = "啟用 aptX Adaptive 96 kHz 時無法使用空間音訊。"
            return
        }
        let pref = preference ?? spatialState.preference ?? 1
        let ht = headTracking ?? spatialState.headTracking ?? false
        let vs = virtualSurround ?? spatialState.virtualSurround ?? false
        let transport = session.configTransport
        let gen = transport.generation
        spatialBusy = true
        spatialError = nil

        workerQueue.async { [weak self] in
            do {
                _ = try transport.exchange(
                    opcode: 0xF2,
                    builder: {
                        SpatialProtocol.buildSpatialWrite(
                            counter: $0,
                            enabled: enabled,
                            preference: pref,
                            headTracking: ht,
                            virtualSurround: vs
                        )
                    },
                    timeout: 2.5,
                    session: gen,
                    configID: SpatialProtocol.configSpatialWrite,
                    namespace: "spatial"
                )
                DispatchQueue.main.async {
                    self?.spatialState.spatialEnabled = enabled
                    self?.spatialState.preference = pref
                    self?.spatialState.headTracking = ht
                    self?.spatialState.virtualSurround = vs
                    self?.spatialBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.spatialError = error.localizedDescription
                    self?.spatialBusy = false
                }
            }
        }
    }

    func writeSpatialBool(configID: UInt16, enabled: Bool) {
        guard phase == .ready, capabilities.spatial.isSupported else { return }
        let transport = session.configTransport
        let gen = transport.generation
        spatialBusy = true
        spatialError = nil

        workerQueue.async { [weak self] in
            do {
                _ = try transport.exchange(
                    opcode: 0xF2,
                    builder: { SpatialProtocol.buildBoolWrite(counter: $0, configID: configID, enabled: enabled) },
                    timeout: 2.5,
                    session: gen,
                    configID: configID,
                    namespace: "spatial"
                )
                DispatchQueue.main.async {
                    if configID == SpatialProtocol.configNotifySound {
                        self?.spatialState.notifySound = enabled
                    } else if configID == SpatialProtocol.configLegacyVirtualSurround {
                        self?.spatialState.legacyVirtualSurround = enabled
                    }
                    self?.spatialBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.spatialError = error.localizedDescription
                    self?.spatialBusy = false
                }
            }
        }
    }

    func writeSpatialAudioMode(_ mode: Int) {
        guard phase == .ready, capabilities.spatial.hasAudioModeSelector else { return }
        let transport = session.configTransport
        let gen = transport.generation
        spatialBusy = true
        spatialError = nil

        workerQueue.async { [weak self] in
            do {
                _ = try transport.exchange(
                    opcode: 0xF2,
                    builder: { SpatialProtocol.buildAudioModeWrite(counter: $0, mode: mode) },
                    timeout: 2.5,
                    session: gen,
                    configID: SpatialProtocol.configDolbyMode,
                    namespace: "spatial"
                )
                DispatchQueue.main.async {
                    self?.spatialState.audioMode = mode
                    self?.spatialBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.spatialError = error.localizedDescription
                    self?.spatialBusy = false
                }
            }
        }
    }

    func writeSpatialScene(enabled: Bool, scene: Int?) {
        guard phase == .ready, capabilities.spatial.hasScenes else { return }
        let transport = session.configTransport
        let gen = transport.generation
        spatialBusy = true
        spatialError = nil

        workerQueue.async { [weak self] in
            do {
                _ = try transport.exchange(
                    opcode: 0xF2,
                    builder: { SpatialProtocol.buildSceneWrite(counter: $0, enabled: enabled, scene: scene) },
                    timeout: 2.5,
                    session: gen,
                    configID: SpatialProtocol.configSceneRendering,
                    namespace: "spatial"
                )
                DispatchQueue.main.async {
                    self?.spatialState.sceneEnabled = enabled
                    self?.spatialState.scene = scene
                    self?.spatialBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self?.spatialError = error.localizedDescription
                    self?.spatialBusy = false
                }
            }
        }
    }
}
