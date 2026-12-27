import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let preferences = AppPreferences()
    lazy var manager = BudsManager(preferences: preferences)
    let uiState = MenuBarUIState()
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu bar accessory app: no Dock icon.
        NSApp.setActivationPolicy(.accessory)
        LocalNotifier.requestPermissionIfNeeded()
        statusBarController = StatusBarController(
            manager: manager,
            preferences: preferences,
            uiState: uiState
        )
    }
}

@main
struct MiBudsMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Menu bar icon & native NSMenu are managed by StatusBarController for
        // pixel-perfect macOS anchoring (no MenuBarExtra displacement) and lower power usage.
        Settings {
            EmptyView()
        }
    }
}
