import Foundation
import ServiceManagement

/// Opens Sidebrief when the user logs in. The switch always shows what macOS really does.
@MainActor
public final class LaunchAtLoginManager: ObservableObject {
    public static let shared = LaunchAtLoginManager()

    @Published public private(set) var isEnabled = false
    /// Why the switch isn't where the user put it, or nil.
    @Published public private(set) var problem: String?
    /// macOS lets the user turn login items off in System Settings, and then only they can turn them on again.
    @Published public private(set) var needsApproval = false

    private init() { refresh() }

    public func refresh() {
        guard AppDataLocation.isLive else { return }
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled
        needsApproval = status == .requiresApproval
        problem = needsApproval ? "macOS has turned this off. Allow Sidebrief in System Settings, General, Login Items." : nil
    }

    public func setEnabled(_ enable: Bool) {
        // Tests and previews must not register themselves as a login item.
        guard AppDataLocation.isLive else { return isEnabled = enable }
        var failure: String?
        do {
            if enable { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failure = "macOS didn't accept the change. \(error.localizedDescription)"
        }
        refresh()
        if !needsApproval, isEnabled != enable { problem = failure ?? "macOS didn't accept the change." }
    }

    public func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
