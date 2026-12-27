import SwiftUI

// MARK: - Battery Card

struct BatteryCardView: View {
    let battery: BatteryStatus?
    let lastUpdated: Date?
    let isReady: Bool
    let onRefresh: () -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        MiCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(
                    title: "電池狀態",
                    icon: "battery.100",
                    onRefresh: isReady ? onRefresh : nil
                )

                HStack(spacing: 8) {
                    BatteryTile(label: "左耳", icon: "earbud.left", reading: battery?.left)
                    BatteryTile(label: "右耳", icon: "earbud.right", reading: battery?.right)
                    BatteryTile(label: "充電盒", icon: "case", reading: battery?.chargingCase)
                }

                if let updated = lastUpdated {
                    Text("最後更新：\(Self.timeFormatter.string(from: updated))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }
}

private struct BatteryTile: View {
    let label: String
    let icon: String
    let reading: ComponentBattery?

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundColor(reading != nil ? .primary : .secondary.opacity(0.5))

            HStack(spacing: 2) {
                if reading?.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.green)
                }
                Text(reading.map { "\($0.percent)%" } ?? "--")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(reading != nil ? .primary : .secondary)
            }

            ProgressView(value: Double(reading?.percent ?? 0), total: 100)
                .progressViewStyle(.linear)
                .tint(MiTheme.batteryColor(for: reading?.percent))
                .frame(height: 4)

            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Noise Control

struct NoiseControlSection: View {
    @ObservedObject var manager: BudsManager
    @ObservedObject var uiState: MenuBarUIState

    private func summaryText(caps: NoiseCapabilities) -> String {
        guard let state = manager.noiseState, let mode = state.noiseMode else {
            return "尚未讀取"
        }
        if mode == .off {
            return "關閉"
        }
        if mode == .anc && caps.adaptiveTransport == .switchToggle && state.adaptive == true {
            return "降噪 · 自適應"
        }
        if let lvl = state.level, caps.levels(for: mode).contains(lvl) {
            return "\(mode.label) · \(caps.levelLabel(mode: mode, value: lvl))"
        }
        return mode.label
    }

    var body: some View {
        let caps = manager.capabilities.noise
        let currentMode = manager.noiseState?.noiseMode
        let adaptiveSwitchOn = (caps.adaptiveTransport == .switchToggle && manager.noiseState?.adaptive == true)

        MiCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SectionHeader(
                        title: "噪音控制",
                        icon: "headphones",
                        isBusy: manager.noiseBusy,
                        onRefresh: { manager.refreshNoise() }
                    )
                }

                // Current confirmed state subtitle
                HStack {
                    Text("目前狀態：\(summaryText(caps: caps))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    if let wearMsg = currentMode.flatMap({
                        NoiseProtocol.wearRequirement(capabilities: caps, wear: manager.noiseState?.wear, mode: $0)
                    }) {
                        Text(wearMsg)
                            .font(.caption2)
                            .foregroundColor(.orange)
                            .lineLimit(1)
                    }
                }

                // Primary mode buttons: 降噪 / 通透 / 關閉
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
                            VStack(spacing: 4) {
                                if isPending {
                                    ProgressView()
                                        .controlSize(.small)
                                        .scaleEffect(0.75)
                                        .frame(height: 15)
                                } else {
                                    Image(systemName: mode.systemImage)
                                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                                        .frame(height: 15)
                                }
                                Text(mode.label)
                                    .font(.caption.weight(.medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                selected ? Color.accentColor : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(isPending ? Color.accentColor : Color.clear, lineWidth: 1.5)
                            )
                            .foregroundColor(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(manager.noiseBusy)
                    }
                }

                // Level controls (slider for >6 levels such as 20-level ANC; pills for discrete levels)
                if let mode = currentMode, mode != .off {
                    let sliderLevels = caps.sliderLevels(for: mode)
                    let specialLevels = caps.specialLevels(for: mode)
                    let activeLevel = manager.noiseState?.level
                    let specialActive = activeLevel.map { specialLevels.contains($0) } ?? false

                    if sliderLevels.count > 6 {
                        let currentIdx = activeLevel.flatMap { sliderLevels.firstIndex(of: $0) } ?? 0
                        let previewIdx = (uiState.noiseSliderPreviewMode == mode ? uiState.noiseSliderPreviewIndex : nil)
                        let displayIdx = Int((previewIdx ?? Double(currentIdx)).rounded())
                            .clamped(to: 0...(sliderLevels.count - 1))
                        let displayLevel = sliderLevels[displayIdx]
                        let sliderEnabled = !manager.noiseBusy && !adaptiveSwitchOn && !specialActive

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(mode.label)強度")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(adaptiveSwitchOn ? "自適應" : caps.levelLabel(mode: mode, value: displayLevel))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundColor(sliderEnabled ? .primary : .secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { previewIdx ?? Double(currentIdx) },
                                    set: { newVal in
                                        uiState.noiseSliderPreviewMode = mode
                                        uiState.noiseSliderPreviewIndex = newVal
                                    }
                                ),
                                in: 0...Double(sliderLevels.count - 1),
                                step: 1,
                                onEditingChanged: { editing in
                                    if !editing {
                                        let targetIdx = Int((uiState.noiseSliderPreviewIndex ?? Double(currentIdx)).rounded())
                                            .clamped(to: 0...(sliderLevels.count - 1))
                                        let targetLevel = sliderLevels[targetIdx]
                                        uiState.noiseSliderPreviewIndex = nil
                                        uiState.noiseSliderPreviewMode = nil
                                        if targetLevel != activeLevel {
                                            manager.setNoise(mode: mode, level: targetLevel)
                                        }
                                    }
                                }
                            )
                            .controlSize(.small)
                            .disabled(!sliderEnabled)
                            .opacity(sliderEnabled ? 1.0 : 0.4)
                        }
                    } else if sliderLevels.count > 1 {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(mode.label)等級")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], spacing: 6) {
                                ForEach(sliderLevels, id: \.self) { level in
                                    let isActive = !adaptiveSwitchOn && activeLevel == level
                                    let isPending = manager.noiseBusy && manager.noisePendingMode == mode && manager.noisePendingLevel == level
                                    Button {
                                        manager.setNoise(mode: mode, level: level)
                                    } label: {
                                        HStack(spacing: 4) {
                                            if isPending {
                                                ProgressView().controlSize(.small).scaleEffect(0.6)
                                            }
                                            Text(caps.levelLabel(mode: mode, value: level))
                                                .font(.caption2.weight(.medium))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(
                                            isActive ? Color.accentColor.opacity(0.9) : Color.primary.opacity(0.05),
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .foregroundColor(isActive ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(manager.noiseBusy || adaptiveSwitchOn)
                                    .opacity(adaptiveSwitchOn ? 0.45 : 1.0)
                                }
                            }
                        }
                    }

                    // Legacy special ANC buttons (自適應 / 抗風噪)
                    if mode == .anc && !specialLevels.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(specialLevels, id: \.self) { level in
                                let isActive = activeLevel == level
                                let isPending = manager.noiseBusy && manager.noisePendingMode == .anc && manager.noisePendingLevel == level
                                Button {
                                    manager.toggleSpecialANCLevel(level)
                                } label: {
                                    HStack(spacing: 5) {
                                        if isPending {
                                            ProgressView().controlSize(.small).scaleEffect(0.6)
                                        } else {
                                            Image(systemName: level == 3 ? "sparkles" : "wind")
                                                .font(.system(size: 11))
                                        }
                                        Text(caps.levelLabel(mode: .anc, value: level))
                                            .font(.caption2.weight(.medium))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        isActive ? Color.accentColor.opacity(0.9) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )
                                    .foregroundColor(isActive ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                                .disabled(manager.noiseBusy)
                            }
                        }
                    }

                    // Modern adaptive ANC switch (auto_fit: 1 / config 0x0025)
                    if mode == .anc && caps.adaptiveTransport == .switchToggle {
                        HStack {
                            Image(systemName: "sparkles")
                                .font(.caption)
                                .foregroundColor(.accentColor)
                            Toggle("自適應降噪", isOn: Binding(
                                get: { manager.noiseState?.adaptive ?? false },
                                set: { manager.setAdaptiveNoise($0) }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.caption)
                            .disabled(manager.noiseBusy)
                            if manager.noisePendingAdaptive {
                                ProgressView().controlSize(.small).scaleEffect(0.7)
                            }
                        }
                    }
                }

                if let err = manager.noiseError {
                    HStack(spacing: 6) {
                        Text(err)
                            .font(.caption2)
                            .foregroundColor(.red)
                        Spacer()
                        Button("重試") {
                            manager.refreshNoise()
                        }
                        .font(.caption2)
                        .buttonStyle(.link)
                        .disabled(manager.noiseBusy)
                    }
                }
            }
        }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Low Latency / Game Mode

struct LatencySection: View {
    @ObservedObject var manager: BudsManager

    var body: some View {
        MiCard {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(
                    title: "遊戲模式（低延遲）",
                    icon: "gamecontroller",
                    isBusy: manager.latencyBusy,
                    onRefresh: { manager.refreshLatency() }
                )

                Toggle(isOn: Binding(
                    get: { manager.lowLatencyEnabled ?? false },
                    set: { manager.setLowLatency($0) }
                )) {
                    HStack {
                        Text(manager.lowLatencyEnabled == true ? "已開啟" : (manager.lowLatencyEnabled == false ? "已關閉" : "尚未讀取"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(manager.latencyBusy)

                if let err = manager.latencyError {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                }
            }
        }
    }
}

// MARK: - Equalizer (including Custom EQ when reported in catalog)

struct EqualizerSection: View {
    @ObservedObject var manager: BudsManager
    @ObservedObject var uiState: MenuBarUIState

    var body: some View {
        let profiles = manager.capabilities.profiles
        let supportsCustom = manager.capabilities.supports(.customEQ)

        MiCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(
                    title: "等化器",
                    icon: "slider.vertical.3",
                    isBusy: manager.eqBusy,
                    onRefresh: { manager.refreshEq() }
                )

                if !profiles.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], spacing: 6) {
                        ForEach(profiles, id: \.self) { profileID in
                            let selected = manager.eqState.profile == profileID
                            Button {
                                manager.setEqProfile(profileID)
                                if profileID == 10 { uiState.showBandEditor = true }
                            } label: {
                                Text(EqualizerProtocol.label(for: profileID))
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 4)
                                    .background(
                                        selected ? Color.accentColor : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )
                                    .foregroundColor(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                            .disabled(manager.eqBusy)
                        }
                    }
                }

                if supportsCustom {
                    DisclosureGroup("自訂頻段調整", isExpanded: $uiState.showBandEditor) {
                        if let custom = manager.eqState.custom {
                            let activeBands = uiState.draftEqBands.count == custom.bands.count ? uiState.draftEqBands : custom.bands
                            VStack(spacing: 8) {
                                ForEach(Array(activeBands.enumerated()), id: \.offset) { idx, band in
                                    HStack(spacing: 8) {
                                        Text(formatFreq(band.frequency))
                                            .font(.caption2.monospacedDigit())
                                            .frame(width: 44, alignment: .leading)
                                        Slider(
                                            value: Binding(
                                                get: { Double(activeBands[idx].gain) },
                                                set: { newVal in
                                                    if uiState.draftEqBands.count != custom.bands.count {
                                                        uiState.draftEqBands = custom.bands
                                                    }
                                                    uiState.draftEqBands[idx].gain = Int(newVal.rounded())
                                                }
                                            ),
                                            in: Double(-custom.bound)...Double(custom.bound),
                                            step: 1
                                        )
                                        .controlSize(.mini)
                                        Text(String(format: "%+d", activeBands[idx].gain))
                                            .font(.caption2.monospacedDigit())
                                            .frame(width: 26, alignment: .trailing)
                                    }
                                }
                                HStack {
                                    Button("預覽") {
                                        manager.applyCustomEq(bands: activeBands, bound: custom.bound, preview: true)
                                    }
                                    .controlSize(.small)
                                    Button("重設") {
                                        manager.resetCustomEq()
                                        uiState.draftEqBands = []
                                    }
                                    .controlSize(.small)
                                    Spacer()
                                    Button("儲存") {
                                        manager.applyCustomEq(bands: activeBands, bound: custom.bound, preview: false)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.top, 6)
                        } else {
                            Text("按下右上角重新整理以讀取耳機自訂頻段。")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.top, 4)
                        }
                    }
                    .font(.caption)
                }

                if let err = manager.eqError {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                }
            }
        }
        .onChange(of: manager.eqState.custom?.bands) { newBands in
            if let newBands { uiState.draftEqBands = newBands }
        }
    }

    private func formatFreq(_ hz: Int) -> String {
        hz >= 1000 ? "\(hz / 1000)kHz" : "\(hz)Hz"
    }
}

// MARK: - Spatial Audio

struct SpatialSection: View {
    @ObservedObject var manager: BudsManager

    var body: some View {
        let caps = manager.capabilities.spatial
        let st = manager.spatialState

        MiCard {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(
                    title: "空間音訊",
                    icon: "airpodspro.chargingcase.wireless",
                    isBusy: manager.spatialBusy,
                    onRefresh: { manager.refreshSpatial() }
                )

                if caps.spatial {
                    Toggle("啟用空間音訊", isOn: Binding(
                        get: { st.spatialEnabled ?? false },
                        set: { manager.writeSpatial(enabled: $0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)

                    if caps.headTracking {
                        Toggle("頭部追蹤", isOn: Binding(
                            get: { st.headTracking ?? false },
                            set: { manager.writeSpatial(enabled: st.spatialEnabled ?? true, headTracking: $0) }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption)
                    }

                    if caps.virtualSurround {
                        Toggle("虛擬環繞音效", isOn: Binding(
                            get: { st.virtualSurround ?? false },
                            set: { manager.writeSpatial(enabled: st.spatialEnabled ?? true, virtualSurround: $0) }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption)
                    }

                    if caps.preference {
                        Picker("偏好設定", selection: Binding(
                            get: { st.preference ?? 1 },
                            set: { manager.writeSpatial(enabled: st.spatialEnabled ?? true, preference: $0) }
                        )) {
                            Text("高音質").tag(0)
                            Text("低延遲").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                    }

                    if caps.hasAudioModeSelector {
                        Picker("音訊模式", selection: Binding(
                            get: { st.audioMode ?? caps.audioModes.first ?? 0 },
                            set: { manager.writeSpatialAudioMode($0) }
                        )) {
                            ForEach(caps.audioModes, id: \.self) { m in
                                Text(SpatialCapabilities.audioModeLabels[m] ?? "\(m)").tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                    }

                    if caps.hasScenes {
                        HStack {
                            Text("場景模式")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { (st.sceneEnabled == true) ? (st.scene ?? 0) : 0 },
                                set: { val in
                                    if val == 0 {
                                        manager.writeSpatialScene(enabled: false, scene: nil)
                                    } else {
                                        manager.writeSpatialScene(enabled: true, scene: val)
                                    }
                                }
                            )) {
                                Text("關閉").tag(0)
                                ForEach(caps.scenes, id: \.self) { s in
                                    Text(SpatialCapabilities.sceneLabels[s] ?? "\(s)").tag(s)
                                }
                            }
                            .controlSize(.small)
                            .frame(width: 120)
                        }
                    }
                }

                if caps.notifySound {
                    Toggle("空間音訊提示音", isOn: Binding(
                        get: { st.notifySound ?? false },
                        set: { manager.writeSpatialBool(configID: SpatialProtocol.configNotifySound, enabled: $0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)
                }

                if caps.legacyVirtualSurround {
                    Toggle("虛擬環繞音效", isOn: Binding(
                        get: { st.legacyVirtualSurround ?? false },
                        set: { manager.writeSpatialBool(configID: SpatialProtocol.configLegacyVirtualSurround, enabled: $0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)
                }

                if let err = manager.spatialError {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                }
            }
        }
    }
}

// MARK: - Gestures

struct GesturesSection: View {
    @ObservedObject var manager: BudsManager
    @ObservedObject var uiState: MenuBarUIState

    var body: some View {
        let supported = manager.capabilities.gestures.keys.sorted()

        MiCard {
            DisclosureGroup(isExpanded: $uiState.gesturesExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if supported.isEmpty {
                        Text("此裝置尚無支援的手勢設定。")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(supported, id: \.self) { gesture in
                            if gesture == 5 && manager.gestures[5] == nil {
                                EmptyView()
                            } else {
                                GestureRowView(manager: manager, gesture: gesture)
                            }
                        }
                    }
                    if let err = manager.gestureError {
                        Text(err)
                            .font(.caption2)
                            .foregroundColor(.red)
                    }
                }
                .padding(.top, 8)
            } label: {
                SectionHeader(
                    title: "手勢設定",
                    icon: "hand.tap",
                    isBusy: manager.gestureBusy,
                    onRefresh: { manager.refreshGestures() }
                )
            }
            .onChange(of: uiState.gesturesExpanded) { isOpen in
                if isOpen && manager.gestures.isEmpty {
                    manager.refreshGestures()
                }
            }
        }
    }
}

private struct GestureRowView: View {
    @ObservedObject var manager: BudsManager
    let gesture: Int

    var body: some View {
        let actions = manager.capabilities.gestures[gesture] ?? []
        let assignment = manager.gestures[gesture]

        VStack(alignment: .leading, spacing: 4) {
            Text(GestureProtocol.gestureName(gesture))
                .font(.caption.weight(.semibold))

            if GestureProtocol.isMfb(gesture) {
                HStack {
                    Text("按鈕")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    actionPicker(side: .common, current: assignment?.left, actions: actions)
                }
            } else {
                HStack {
                    Text("左")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    actionPicker(side: .left, current: assignment?.left, actions: actions)
                    Text("右")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    actionPicker(side: .right, current: assignment?.right, actions: actions)
                }
            }
        }
        .padding(7)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func actionPicker(side: GestureSide, current: Int?, actions: [Int]) -> some View {
        Picker("", selection: Binding(
            get: { current ?? actions.first ?? 0 },
            set: { manager.setGestureAssignment(gesture: gesture, side: side, action: $0) }
        )) {
            ForEach(actions, id: \.self) { act in
                Text(GestureProtocol.actionName(gesture: gesture, action: act)).tag(act)
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(maxWidth: .infinity)
        .disabled(manager.gestureBusy)
    }
}
