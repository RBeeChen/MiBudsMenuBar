import SwiftUI
import AppKit

struct MenuBarView: View {
    @ObservedObject var manager: BudsManager
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var uiState: MenuBarUIState

    private var visibleDevices: [PairedDeviceInfo] {
        if preferences.showOnlyCatalogDevices {
            return manager.pairedDevices.filter { $0.isRecognizedInCatalog }
        }
        return manager.pairedDevices
    }

    private var isMinimal: Bool {
        preferences.minimalMode && !uiState.showingSettings
    }

    private var activeWidth: CGFloat {
        isMinimal ? MiTheme.minimalPopoverWidth : MiTheme.popoverWidth
    }

    var body: some View {
        Group {
            if uiState.showingSettings {
                SettingsView(manager: manager, preferences: preferences, uiState: uiState) {
                    uiState.showingSettings = false
                }
            } else if preferences.minimalMode {
                minimalContent
            } else {
                standardContent
            }
        }
        .padding(.top, 26)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(width: activeWidth)
        .fixedSize(horizontal: true, vertical: true)
        .onAppear {
            manager.refreshPairedDevices()
        }
    }

    // MARK: - Minimal Mode (Battery + Noise Control Only, Low Power)

    private var minimalContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StatusDot(phase: manager.phase)
                Text(manager.phase == .ready ? manager.selectedDeviceName : "MiBuds")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if manager.phase == .ready {
                    Button {
                        manager.requestBatteryAndIdentity()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("更新電量")
                }
                Button {
                    uiState.showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("設定")
            }

            if manager.phase == .ready {
                MinimalBatteryBar(battery: manager.battery)

                if manager.capabilities.supports(.noise) && manager.capabilities.noise.isSupported {
                    MinimalNoiseBar(manager: manager)
                }
            } else {
                connectionBar
            }

            HStack {
                if manager.phase == .ready {
                    Button("中斷") {
                        manager.disconnect()
                    }
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                } else {
                    Text(manager.statusMessage)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("結束") {
                    manager.disconnect()
                    NSApp.terminate(nil)
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
            }
        }
    }

    private var hasAnyVisibleStandardCard: Bool {
        if preferences.effectiveShow(.battery) || preferences.effectiveShow(.history) { return true }
        if preferences.effectiveShow(.noise) && manager.capabilities.supports(.noise) && manager.capabilities.noise.isSupported { return true }
        if preferences.effectiveShow(.latency) && manager.capabilities.supports(.latency) { return true }
        if preferences.effectiveShow(.eq) && manager.capabilities.supports(.eq) { return true }
        if preferences.effectiveShow(.spatial) && manager.capabilities.supports(.spatial) && manager.capabilities.spatial.isSupported { return true }
        if preferences.effectiveShow(.gestures) && manager.capabilities.supports(.gestures) { return true }
        return false
    }

    // MARK: - Standard Mode (Simplified + User-Selected Modules)

    private var standardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Clean Header
            HStack(spacing: 8) {
                StatusDot(phase: manager.phase)
                VStack(alignment: .leading, spacing: 1) {
                    Text(manager.phase == .ready ? manager.selectedDeviceName : "MiBuds MenuBar")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(manager.statusMessage)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    uiState.showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("設定與顯示項目")
            }

            connectionBar

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 10) {
                    if manager.phase == .ready {
                        if preferences.effectiveShow(.battery) {
                            BatteryCardView(
                                battery: manager.battery,
                                lastUpdated: manager.lastBatteryUpdated,
                                isReady: true,
                                onRefresh: { manager.requestBatteryAndIdentity() }
                            )
                        }

                        if preferences.effectiveShow(.noise)
                            && manager.capabilities.supports(.noise)
                            && manager.capabilities.noise.isSupported {
                            NoiseControlSection(manager: manager, uiState: uiState)
                        }

                        if preferences.effectiveShow(.latency) && manager.capabilities.supports(.latency) {
                            LatencySection(manager: manager)
                        }

                        if preferences.effectiveShow(.eq) && manager.capabilities.supports(.eq) {
                            EqualizerSection(manager: manager, uiState: uiState)
                        }

                        if preferences.effectiveShow(.spatial)
                            && manager.capabilities.supports(.spatial)
                            && manager.capabilities.spatial.isSupported {
                            SpatialSection(manager: manager)
                        }

                        if preferences.effectiveShow(.gestures) && manager.capabilities.supports(.gestures) {
                            GesturesSection(manager: manager, uiState: uiState)
                        }

                        if preferences.effectiveShow(.history) {
                            DisclosureGroup("電池歷史圖表", isExpanded: $uiState.showingHistory) {
                                BatteryHistoryView(preferences: preferences, uiState: uiState)
                                    .padding(.top, 4)
                            }
                            .font(.caption)
                            .padding(.horizontal, 4)
                        }

                        if !hasAnyVisibleStandardCard {
                            MiCard {
                                VStack(spacing: 6) {
                                    Text("尚未勾選要顯示的功能項目。")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Button("前往設定勾選") {
                                        uiState.showingSettings = true
                                    }
                                    .controlSize(.small)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            }
                        }
                    } else {
                        MiCard {
                            VStack(spacing: 8) {
                                Image(systemName: "headphones")
                                    .font(.system(size: 22))
                                    .foregroundColor(.secondary)
                                Text("請先在系統藍牙設定連線耳機，再點擊上方「連線」。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("開啟系統藍牙設定") {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .controlSize(.small)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                    }
                }
                .padding(.bottom, 4)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                    }
                )
            }
            .onPreferenceChange(ContentHeightKey.self) { measured in
                if measured > 40 && abs(uiState.mainContentHeight - measured) > 2 {
                    DispatchQueue.main.async {
                        uiState.mainContentHeight = measured
                    }
                }
            }
            .frame(height: min(max(uiState.mainContentHeight, 120), MiTheme.maxScrollHeight))

            Divider()

            HStack {
                Text("離線 · GPL-3.0")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer()
                Button("結束") {
                    manager.disconnect()
                    NSApp.terminate(nil)
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Shared Connection Bar

    private var connectionBar: some View {
        MiCard {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Picker("", selection: Binding(
                        get: { manager.selectedAddress ?? "" },
                        set: { manager.selectedAddress = $0.isEmpty ? nil : $0 }
                    )) {
                        if visibleDevices.isEmpty {
                            Text("找不到已配對裝置").tag("")
                        } else {
                            ForEach(visibleDevices) { dev in
                                Text("\(dev.isSystemConnected ? "● " : "")\(dev.name)")
                                    .tag(dev.address)
                            }
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(manager.phase == .ready || manager.phase == .resolvingSDP || manager.phase == .openingChannel || manager.phase == .authenticating)

                    Button {
                        manager.refreshPairedDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if manager.phase == .ready {
                        Button("中斷") {
                            manager.disconnect()
                        }
                        .controlSize(.small)
                    } else if manager.phase == .resolvingSDP || manager.phase == .openingChannel || manager.phase == .authenticating {
                        Button("取消") {
                            manager.disconnect()
                        }
                        .controlSize(.small)
                    } else {
                        Button("連線") {
                            manager.connect()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(manager.selectedAddress == nil)
                    }
                }

                if let err = manager.errorMessage, manager.phase == .failed {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Compact Minimal Mode Components

private struct MinimalBatteryBar: View {
    let battery: BatteryStatus?

    var body: some View {
        HStack(spacing: 8) {
            MinimalBatteryCell(label: "L", reading: battery?.left)
            Divider().frame(height: 24)
            MinimalBatteryCell(label: "R", reading: battery?.right)
            if let caseReading = battery?.chargingCase {
                Divider().frame(height: 24)
                MinimalBatteryCell(label: "盒", reading: caseReading)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct MinimalBatteryCell: View {
    let label: String
    let reading: ComponentBattery?

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                if reading?.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8))
                        .foregroundColor(.green)
                }
                Text(reading.map { "\($0.percent)%" } ?? "--")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(reading != nil ? MiTheme.batteryColor(for: reading?.percent) : .secondary)
            }
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct MinimalNoiseBar: View {
    @ObservedObject var manager: BudsManager

    var body: some View {
        let caps = manager.capabilities.noise
        let currentMode = manager.noiseState?.noiseMode

        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(caps.orderedDisplayModes) { mode in
                    let selected = currentMode == mode
                    let isPending = manager.noiseBusy && manager.noisePendingLevel == nil && manager.noisePendingMode == mode
                    Button {
                        if selected {
                            manager.refreshNoise()
                        } else {
                            manager.setNoise(mode: mode)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isPending {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.6)
                            } else {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 11))
                            }
                            Text(mode.label)
                                .font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            selected ? Color.accentColor : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .foregroundColor(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(manager.noiseBusy)
                }
            }

            if let err = manager.noiseError {
                HStack {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(1)
                    Spacer()
                    Button("重試") { manager.refreshNoise() }
                        .font(.caption2)
                        .buttonStyle(.link)
                }
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
