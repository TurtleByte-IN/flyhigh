import Foundation
import ServiceManagement

/// FlyHigh's two entries in the system's login item service (`SMAppService`): the helper, a
/// launchd agent inside the app bundle, and FlyHigh itself opening at login.
enum LoginItems {
    static var helper: SMAppService { .agent(plistName: ShortcutHandoff.helperPlistName) }
    static var app: SMAppService { .mainApp }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }

    static func state(of service: SMAppService) -> HelperState {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .notRegistered
        }
    }

    /// Switching on what is on, or off what is off, is not an error.
    static func set(_ service: SMAppService, enabled: Bool) throws {
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch let error as NSError where error.code == (enabled ? kSMErrorAlreadyRegistered : kSMErrorJobNotFound) {
            return
        }
    }

    /// The helper program in this copy of FlyHigh.
    static var helperExecutable: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/FlyHighHelper.app/Contents/MacOS/FlyHighHelper")
    }

    private static let registeredBuildKey = "flyhigh.shortcut.helperBuild"

    /// Size and modification time of the helper program: different after every update.
    private static var helperBuild: String? {
        guard let values = try? helperExecutable.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
            let size = values.fileSize, let modified = values.contentModificationDate
        else { return nil }
        return "\(size)-\(modified.timeIntervalSince1970)"
    }

    static func rememberHelperBuild() {
        UserDefaults.standard.set(helperBuild, forKey: registeredBuildKey)
    }

    /// The system keeps running the helper it was given until it is registered again
    /// (`SMAppService.h`: "If an app updates either the plist or the executable for a
    /// LaunchAgent … the SMAppService must be re-registered or it may not launch"). So after
    /// FlyHigh was updated, an enabled helper is taken out and put back.
    static func refreshHelperAfterUpdate() {
        guard helper.status == .enabled, let build = helperBuild,
            UserDefaults.standard.string(forKey: registeredBuildKey) != build
        else { return }
        Task.detached {
            let service = helper
            try? await service.unregister()
            try? service.register()
            await MainActor.run { rememberHelperBuild() }
        }
    }
}
