import Foundation
import ServiceManagement

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isEnabled: Bool { status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("TinySnip: login item change failed: \(error.localizedDescription)")
        }
    }

    /// Login at startup is on by default: turned on once, at the first launch from /Applications,
    /// so a build-folder copy never registers itself.
    static func applyDefaultOnce() {
        let key = "didApplyDefaultLoginItem"
        guard !UserDefaults.standard.bool(forKey: key), Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: key)
        if status != .enabled { set(true) }
    }
}
