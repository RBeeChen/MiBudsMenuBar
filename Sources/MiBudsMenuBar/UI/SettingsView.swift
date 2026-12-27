import SwiftUI

struct SettingsView: View {
    @ObservedObject var manager: BudsManager
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var uiState: MenuBarUIState
    let onBack: () -> Void

    private var supportedModules: [HomeModule] {
        guard manager.phase == .ready else { return HomeModule.allCases }
        return HomeModule.allCases.filter { mod in
            switch mod {
            case .battery, .history: return true
            case .noise: return manager.capabilities.supports(.noise) && manager.capabilities.noise.isSupported
            case .latency: return manager.capabilities.supports(.latency)
            case .eq: return manager.capabilities.supports(.eq)
            case .spatial: return manager.capabilities.supports(.spatial) && manager.capabilities.spatial.isSupported
            case .gestures: return manager.capabilities.supports(.gestures)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: onBack) {
                    Label("返回", systemImage: "chevron.left")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("設定")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Spacer().frame(width: 44)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 10) {
                    // Minimal mode (power-saving simplified UI)
                    MiCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: $preferences.minimalMode) {
                                HStack(spacing: 6) {
                                    Image(systemName: "leaf.fill")
                                        .foregroundColor(.green)
                                        .font(.caption)
                                    Text("極簡模式（省電）")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            Text("僅顯示電量（左 / 右 / 充電盒）與噪音控制，並停止背景查詢其他功能，減少耗電與介面負擔。")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    // Customizable home modules (auto-checked by device capabilities)
                    MiCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                SectionHeader(title: "主畫面顯示項目", icon: "checklist")
                                if !preferences.minimalMode {
                                    Button("全選") {
                                        preferences.enabledModules = Set(HomeModule.allCases)
                                        manager.readAllSupportedFeatures()
                                    }
                                    .font(.caption2)
                                    .buttonStyle(.link)
                                }
                            }

                            if preferences.minimalMode {
                                Text("極簡模式已啟用：目前固定只顯示「電量狀態」與「噪音控制」。關閉極簡模式後即可恢復自訂勾選。")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(supportedModules) { module in
                                    Toggle(isOn: Binding(
                                        get: { preferences.isModuleEnabled(module) },
                                        set: { isOn in
                                            preferences.setModule(module, enabled: isOn)
                                            if isOn {
                                                manager.refreshModuleIfEnabled(module)
                                            }
                                        }
                                    )) {
                                        Label(module.label, systemImage: module.systemImage)
                                            .font(.caption)
                                    }
                                    .toggleStyle(.checkbox)
                                    .controlSize(.small)
                                }
                                if manager.phase == .ready && supportedModules.count < HomeModule.allCases.count {
                                    Text("已自動隱藏目前耳機型號不支援的功能。")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }

                    // General preferences
                    MiCard {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "一般", icon: "gearshape")

                            Toggle("自動連線至已配對耳機", isOn: $preferences.autoConnect)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.small)

                            Toggle("本機連線通知", isOn: $preferences.showNotifications)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.small)

                            Toggle("僅顯示目錄中已知型號", isOn: $preferences.showOnlyCatalogDevices)
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.small)

                            HStack {
                                Text("選單列顯示")
                                    .font(.caption)
                                Spacer()
                                Picker("", selection: $preferences.menuBarStyle) {
                                    ForEach(MenuBarDisplayStyle.allCases) { style in
                                        Text(style.label).tag(style)
                                    }
                                }
                                .controlSize(.small)
                                .frame(width: 150)
                            }

                            HStack {
                                Text("電量更新間隔")
                                    .font(.caption)
                                Spacer()
                                Picker("", selection: $preferences.pollingIntervalSeconds) {
                                    Text("15 秒").tag(15.0)
                                    Text("30 秒").tag(30.0)
                                    Text("60 秒").tag(60.0)
                                    Text("120 秒").tag(120.0)
                                    Text("5 分鐘").tag(300.0)
                                    Text("10 分鐘").tag(600.0)
                                }
                                .controlSize(.small)
                                .frame(width: 105)
                                .onChange(of: preferences.pollingIntervalSeconds) { _ in
                                    manager.restartPolling()
                                }
                            }

                            if LoginItemManager.isAvailable {
                                Toggle("登入時自動啟動", isOn: Binding(
                                    get: { uiState.launchAtLogin },
                                    set: { newValue in
                                        switch LoginItemManager.setEnabled(newValue) {
                                        case .success:
                                            uiState.launchAtLogin = newValue
                                            uiState.loginError = nil
                                        case .failure(let err):
                                            uiState.loginError = err.localizedDescription
                                        }
                                    }
                                ))
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            } else {
                                Text("使用 scripts/make_app.sh 打包成 .app 後可啟用開機自動啟動。")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }

                            if let loginError = uiState.loginError {
                                Text(loginError)
                                    .font(.caption2)
                                    .foregroundColor(.red)
                            }
                        }
                    }

                    // Device info + offline note
                    MiCard {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                SectionHeader(title: "裝置與隱私", icon: "lock.shield")
                                Text("完全離線")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.green)
                            }
                            infoRow("名稱", manager.selectedDeviceName)
                            infoRow("型號", manager.capabilities.model.isEmpty ? "—" : manager.capabilities.model)
                            infoRow("VID / PID", manager.identity.map { "0x\($0.vidHex) / 0x\($0.pidHex)" } ?? "—")
                            infoRow("韌體版本", manager.identity?.firmwareVersion ?? "—")
                            infoRow("通道", manager.resolvedService.map { "RFCOMM \($0.channelID) (\($0.authPolicy.rawValue))" } ?? "—")
                            Text("不含網路權限、更新檢查或小米伺服器連線。")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.top, 2)
                        }
                    }

                    // Local debug console
                    MiCard {
                        DisclosureGroup("本機偵錯日誌（\(manager.debugLogs.count)）", isExpanded: $uiState.showLogs) {
                            VStack(alignment: .trailing, spacing: 6) {
                                if manager.debugLogs.isEmpty {
                                    Text("尚無日誌。")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    ScrollView {
                                        Text(manager.debugLogs.joined(separator: "\n"))
                                            .font(.system(size: 10, design: .monospaced))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .frame(height: 110)
                                    .padding(6)
                                    .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                                Button("清除日誌") {
                                    manager.clearLogs()
                                }
                                .font(.caption2)
                                .controlSize(.small)
                            }
                            .padding(.top, 6)
                        }
                        .font(.caption)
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
                if measured > 40 && abs(uiState.settingsContentHeight - measured) > 2 {
                    DispatchQueue.main.async {
                        uiState.settingsContentHeight = measured
                    }
                }
            }
            .frame(height: min(max(uiState.settingsContentHeight, 260), MiTheme.maxScrollHeight))
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
