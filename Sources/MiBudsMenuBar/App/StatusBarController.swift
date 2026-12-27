import AppKit
import SwiftUI
import Combine

/// Manages the native macOS menu bar icon, a Gemini-style native NSMenu dropdown
/// (zero displacement, ultra low power), and a top-right-pinned floating SwiftUI panel
/// so every existing control remains easily accessible without window jumping.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate, NSWindowDelegate {
    private let manager: BudsManager
    private let preferences: AppPreferences
    private let uiState: MenuBarUIState

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var panelWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    init(manager: BudsManager, preferences: AppPreferences, uiState: MenuBarUIState) {
        self.manager = manager
        self.preferences = preferences
        self.uiState = uiState
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        updateStatusButton()
        observeChanges()
    }

    private func observeChanges() {
        manager.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        manager.$battery
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        preferences.$menuBarStyle
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusButton() }
            .store(in: &cancellables)

        preferences.$minimalMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.repositionPanelKeepingTopRight()
            }
            .store(in: &cancellables)

        uiState.$showingSettings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.repositionPanelKeepingTopRight()
            }
            .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let img = NSImage(systemSymbolName: "headphones", accessibilityDescription: "MiBuds")?
            .withSymbolConfiguration(config)
        img?.isTemplate = true
        button.image = img
        button.imagePosition = .imageLeading

        let title = manager.menuBarTitle
        if title.isEmpty {
            button.title = ""
        } else {
            button.title = " \(title)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        }
        button.appearsDisabled = (manager.phase != .ready)
    }

    // MARK: - NSMenuDelegate (rebuilds freshly right before menu opens, exact macOS anchoring)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Header: Device & Battery
        let headerTitle: String
        if manager.phase == .ready {
            headerTitle = manager.selectedDeviceName
        } else if manager.phase == .resolvingSDP || manager.phase == .openingChannel || manager.phase == .authenticating {
            headerTitle = "連線中…"
        } else {
            headerTitle = "MiBuds（未連線）"
        }
        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        headerItem.image = symbolImage(manager.phase == .ready ? "headphones" : "headphones.slash")
        menu.addItem(headerItem)

        if manager.phase == .ready {
            if let b = manager.battery {
                var parts: [String] = []
                if let l = b.left {
                    parts.append("左 \(l.isCharging ? "⚡" : "")\(l.percent)%")
                }
                if let r = b.right {
                    parts.append("右 \(r.isCharging ? "⚡" : "")\(r.percent)%")
                }
                if let c = b.chargingCase {
                    parts.append("盒 \(c.isCharging ? "⚡" : "")\(c.percent)%")
                }
                if !parts.isEmpty {
                    let batItem = NSMenuItem(title: parts.joined(separator: "  ·  "), action: nil, keyEquivalent: "")
                    batItem.isEnabled = false
                    batItem.image = symbolImage("battery.100")
                    menu.addItem(batItem)
                }
            }

            menu.addItem(.separator())

            // Noise Control quick switches: 降噪 / 通透 / 關閉
            if manager.capabilities.supports(.noise) && manager.capabilities.noise.isSupported {
                let noiseCaps = manager.capabilities.noise
                let activeMode = manager.noiseState?.noiseMode

                for mode in noiseCaps.orderedDisplayModes {
                    let item = NSMenuItem(
                        title: mode.label,
                        action: #selector(selectNoiseMode(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = mode.rawValue
                    item.image = symbolImage(mode.systemImage)
                    item.state = (activeMode == mode) ? .on : .off
                    item.isEnabled = !manager.noiseBusy
                    menu.addItem(item)
                }

                // If ANC/Transparency has multiple levels or adaptive toggle, offer a compact submenu
                if let mode = activeMode, mode != .off {
                    let levels = noiseCaps.levels(for: mode)
                    let hasAdaptive = (mode == .anc && noiseCaps.adaptiveTransport == .switchToggle)
                    if levels.count > 1 || hasAdaptive {
                        let sub = NSMenu()
                        sub.autoenablesItems = false
                        for lvl in levels {
                            let lvlItem = NSMenuItem(
                                title: noiseCaps.levelLabel(mode: mode, value: lvl),
                                action: #selector(selectNoiseLevel(_:)),
                                keyEquivalent: ""
                            )
                            lvlItem.target = self
                            lvlItem.representedObject = [mode.rawValue, lvl]
                            lvlItem.state = (manager.noiseState?.level == lvl && !(hasAdaptive && manager.noiseState?.adaptive == true)) ? .on : .off
                            lvlItem.isEnabled = !manager.noiseBusy
                            sub.addItem(lvlItem)
                        }
                        if hasAdaptive {
                            if !levels.isEmpty { sub.addItem(.separator()) }
                            let adapItem = NSMenuItem(
                                title: "自適應降噪",
                                action: #selector(toggleAdaptiveNoise),
                                keyEquivalent: ""
                            )
                            adapItem.target = self
                            adapItem.image = symbolImage("sparkles")
                            adapItem.state = (manager.noiseState?.adaptive == true) ? .on : .off
                            adapItem.isEnabled = !manager.noiseBusy
                            sub.addItem(adapItem)
                        }
                        let parent = NSMenuItem(title: "\(mode.label)等級", action: nil, keyEquivalent: "")
                        parent.image = symbolImage("slider.horizontal.3")
                        parent.submenu = sub
                        menu.addItem(parent)
                    }
                }
                menu.addItem(.separator())
            }

            // Additional quick controls when NOT in minimal mode (preserves all features!)
            if !preferences.minimalMode {
                if preferences.effectiveShow(.latency) && manager.capabilities.supports(.latency) {
                    let latItem = NSMenuItem(
                        title: "遊戲模式（低延遲）",
                        action: #selector(toggleLowLatency),
                        keyEquivalent: ""
                    )
                    latItem.target = self
                    latItem.image = symbolImage("gamecontroller")
                    latItem.state = (manager.lowLatencyEnabled == true) ? .on : .off
                    latItem.isEnabled = !manager.latencyBusy
                    menu.addItem(latItem)
                }

                if preferences.effectiveShow(.eq) && manager.capabilities.supports(.eq) && !manager.capabilities.profiles.isEmpty {
                    let eqSub = NSMenu()
                    eqSub.autoenablesItems = false
                    for profileID in manager.capabilities.profiles {
                        let pItem = NSMenuItem(
                            title: EqualizerProtocol.label(for: profileID),
                            action: #selector(selectEqProfile(_:)),
                            keyEquivalent: ""
                        )
                        pItem.target = self
                        pItem.representedObject = profileID
                        pItem.state = (manager.eqState.profile == profileID) ? .on : .off
                        pItem.isEnabled = !manager.eqBusy
                        eqSub.addItem(pItem)
                    }
                    let eqParent = NSMenuItem(title: "等化器（EQ）", action: nil, keyEquivalent: "")
                    eqParent.image = symbolImage("slider.vertical.3")
                    eqParent.submenu = eqSub
                    menu.addItem(eqParent)
                }

                if preferences.effectiveShow(.spatial) && manager.capabilities.supports(.spatial) && manager.capabilities.spatial.spatial {
                    let spItem = NSMenuItem(
                        title: "空間音訊",
                        action: #selector(toggleSpatial),
                        keyEquivalent: ""
                    )
                    spItem.target = self
                    spItem.image = symbolImage("airpodspro.chargingcase.wireless")
                    spItem.state = (manager.spatialState.spatialEnabled == true) ? .on : .off
                    spItem.isEnabled = !manager.spatialBusy
                    menu.addItem(spItem)
                }

                if (preferences.effectiveShow(.latency) && manager.capabilities.supports(.latency))
                    || (preferences.effectiveShow(.eq) && manager.capabilities.supports(.eq))
                    || (preferences.effectiveShow(.spatial) && manager.capabilities.supports(.spatial) && manager.capabilities.spatial.spatial) {
                    menu.addItem(.separator())
                }
            }
        } else {
            // Disconnected: quick connect to paired devices
            manager.refreshPairedDevices()
            let devices = preferences.showOnlyCatalogDevices
                ? manager.pairedDevices.filter(\.isRecognizedInCatalog)
                : manager.pairedDevices

            if devices.isEmpty {
                let emptyItem = NSMenuItem(title: "找不到已配對裝置", action: nil, keyEquivalent: "")
                emptyItem.isEnabled = false
                menu.addItem(emptyItem)
            } else {
                for dev in devices {
                    let prefix = dev.isSystemConnected ? "● " : ""
                    let devItem = NSMenuItem(
                        title: "連線至 \(prefix)\(dev.name)",
                        action: #selector(connectToDevice(_:)),
                        keyEquivalent: ""
                    )
                    devItem.target = self
                    devItem.representedObject = dev.address
                    devItem.image = symbolImage(dev.isSystemConnected ? "dot.radiowaves.left.and.right" : "headphones")
                    menu.addItem(devItem)
                }
            }
            menu.addItem(.separator())
        }

        // Gemini-style action entries
        let openMiniItem = NSMenuItem(title: "開啟精簡面板", action: #selector(openMinimalPanel), keyEquivalent: "")
        openMiniItem.target = self
        openMiniItem.image = symbolImage("rectangle.topthird.inset.filled")
        menu.addItem(openMiniItem)

        let openFullItem = NSMenuItem(title: "開啟完整控制面板", action: #selector(openFullPanel), keyEquivalent: "")
        openFullItem.target = self
        openFullItem.image = symbolImage("macwindow")
        menu.addItem(openFullItem)

        let settingsItem = NSMenuItem(title: "設定…", action: #selector(openSettingsPanel), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = symbolImage("gearshape")
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let minimalToggle = NSMenuItem(title: "極簡模式（省電）", action: #selector(toggleMinimalMode), keyEquivalent: "")
        minimalToggle.target = self
        minimalToggle.state = preferences.minimalMode ? .on : .off
        menu.addItem(minimalToggle)

        if manager.phase == .ready {
            let refreshItem = NSMenuItem(title: "重新整理電量", action: #selector(refreshBattery), keyEquivalent: "r")
            refreshItem.target = self
            menu.addItem(refreshItem)

            let disconnectItem = NSMenuItem(title: "中斷連線", action: #selector(disconnectDevice), keyEquivalent: "")
            disconnectItem.target = self
            menu.addItem(disconnectItem)
        } else if manager.phase == .resolvingSDP || manager.phase == .openingChannel || manager.phase == .authenticating {
            let cancelItem = NSMenuItem(title: "取消連線", action: #selector(disconnectDevice), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "結束 MiBuds MenuBar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func symbolImage(_ name: String) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }

    // MARK: - Menu Actions

    @objc private func selectNoiseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int, let mode = NoiseMode(rawValue: raw) else { return }
        if manager.noiseState?.noiseMode == mode {
            manager.refreshNoise()
        } else {
            manager.setNoise(mode: mode)
        }
    }

    @objc private func selectNoiseLevel(_ sender: NSMenuItem) {
        guard let arr = sender.representedObject as? [Int], arr.count == 2,
              let mode = NoiseMode(rawValue: arr[0]) else { return }
        manager.setNoise(mode: mode, level: arr[1])
    }

    @objc private func toggleAdaptiveNoise() {
        let next = !(manager.noiseState?.adaptive ?? false)
        manager.setAdaptiveNoise(next)
    }

    @objc private func toggleLowLatency() {
        let next = !(manager.lowLatencyEnabled ?? false)
        manager.setLowLatency(next)
    }

    @objc private func selectEqProfile(_ sender: NSMenuItem) {
        guard let profileID = sender.representedObject as? Int else { return }
        manager.setEqProfile(profileID)
    }

    @objc private func toggleSpatial() {
        let next = !(manager.spatialState.spatialEnabled ?? false)
        manager.writeSpatial(enabled: next)
    }

    @objc private func connectToDevice(_ sender: NSMenuItem) {
        guard let addr = sender.representedObject as? String else { return }
        manager.connect(address: addr)
    }

    @objc private func refreshBattery() {
        manager.requestBatteryAndIdentity()
    }

    @objc private func disconnectDevice() {
        manager.disconnect()
    }

    @objc private func toggleMinimalMode() {
        preferences.minimalMode.toggle()
        if !preferences.minimalMode {
            manager.readAllSupportedFeatures()
        }
    }

    @objc private func openMinimalPanel() {
        preferences.minimalMode = true
        uiState.showingSettings = false
        showPanel(title: "MiBuds 精簡面板")
    }

    @objc private func openFullPanel() {
        preferences.minimalMode = false
        uiState.showingSettings = false
        manager.readAllSupportedFeatures()
        showPanel(title: "MiBuds 控制面板")
    }

    @objc private func openSettingsPanel() {
        uiState.showingSettings = true
        showPanel(title: "MiBuds 設定")
    }

    @objc private func quitApp() {
        manager.disconnect()
        NSApp.terminate(nil)
    }

    // MARK: - Top-Right-Pinned Floating Panel Window (No MenuBarExtra Displacement!)

    private func showPanel(title: String) {
        if panelWindow == nil {
            let rootView = MenuBarView(manager: manager, preferences: preferences, uiState: uiState)
            let hosting = NSHostingController(rootView: rootView)
            hosting.sizingOptions = [.preferredContentSize]

            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: MiTheme.popoverWidth + 24, height: 260),
                styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.title = title
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.delegate = self
            panel.contentViewController = hosting
            panelWindow = panel
        }

        guard let panel = panelWindow else { return }
        panel.title = title
        positionPanelUnderStatusItem(panel)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func positionPanelUnderStatusItem(_ panel: NSWindow) {
        panel.layoutIfNeeded()
        let contentSize = panel.contentViewController?.preferredContentSize ?? panel.frame.size
        let targetWidth = max(280, contentSize.width > 0 ? contentSize.width : panel.frame.width)
        let targetHeight = max(140, contentSize.height > 0 ? contentSize.height : panel.frame.height)

        guard let button = statusItem.button,
              let buttonWindow = button.window
        else {
            panel.setContentSize(NSSize(width: targetWidth, height: targetHeight))
            panel.center()
            return
        }

        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let totalHeight = targetHeight + (panel.frame.height - panel.contentLayoutRect.height)
        var x = buttonRect.maxX - targetWidth
        x = max(visible.minX + 8, min(x, visible.maxX - targetWidth - 8))
        let y = min(visible.maxY - totalHeight - 6, buttonRect.minY - totalHeight - 6)

        panel.setFrame(NSRect(x: x, y: max(visible.minY + 8, y), width: targetWidth, height: totalHeight), display: true)
    }

    private func repositionPanelKeepingTopRight() {
        guard let panel = panelWindow, panel.isVisible else { return }
        let oldTopRight = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panelWindow, panel.isVisible else { return }
            let size = panel.contentViewController?.preferredContentSize ?? panel.frame.size
            let chromeHeight = panel.frame.height - panel.contentLayoutRect.height
            let w = max(280, size.width > 0 ? size.width : panel.frame.width)
            let h = max(140, (size.height > 0 ? size.height : panel.frame.height) + chromeHeight)
            let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let x = max(visible.minX + 8, min(oldTopRight.x - w, visible.maxX - w - 8))
            let y = max(visible.minY + 8, min(oldTopRight.y - h, visible.maxY - h - 6))
            panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true, animate: false)
        }
    }
}
