import Foundation
import ServiceManagement

/// Manages optional launch-at-login via macOS native SMAppService (only works when packaged as a .app bundle).
enum LoginItemManager {
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) -> Result<Void, Error> {
        guard isAvailable else {
            return .failure(NSError(
                domain: "MiBudsMenuBar",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "需以 .app 應用程式方式執行才能設定開機自動啟動。"]
            ))
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
