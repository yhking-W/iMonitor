import Foundation
import ServiceManagement

/// Manages macOS Launch at Login for iMonitor.
/// Uses native `SMAppService.mainApp` when supported, and falls back to a standard
/// user LaunchAgent plist (`~/Library/LaunchAgents/com.local.iMonitor.plist`)
/// so ad-hoc signed or custom-folder `.app` bundles always work reliably.
@MainActor
enum LaunchAtLogin {
    private static let agentLabel = "com.local.iMonitor"
    private static let legacyAgentLabel = "com.local.NetSpeedMonitor"

    private static var launchAgentsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    private static var launchAgentURL: URL {
        launchAgentsDir.appendingPathComponent("\(agentLabel).plist")
    }

    private static var legacyLaunchAgentURL: URL {
        launchAgentsDir.appendingPathComponent("\(legacyAgentLabel).plist")
    }

    static var isEnabled: Bool {
        if SMAppService.mainApp.status == .enabled {
            return true
        }
        return FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        if enabled {
            return enable()
        } else {
            return disable()
        }
    }

    /// Migrates any legacy NetSpeedMonitor launch agent and refreshes the plist path if the `.app` was moved.
    static func syncPathIfNeeded() {
        if FileManager.default.fileExists(atPath: legacyLaunchAgentURL.path) {
            try? FileManager.default.removeItem(at: legacyLaunchAgentURL)
            _ = enable()
            return
        }
        guard FileManager.default.fileExists(atPath: launchAgentURL.path) else { return }
        _ = writeLaunchAgentPlist()
    }

    private static func enable() -> Bool {
        // First try native macOS Login Items registration.
        do {
            try SMAppService.mainApp.register()
            if SMAppService.mainApp.status == .enabled {
                removeLaunchAgentPlist()
                return true
            }
            // If status requires manual approval or did not activate, unregister and use LaunchAgent.
            try? SMAppService.mainApp.unregister()
        } catch {
            // Ad-hoc signed or non-/Applications bundles commonly fall back to LaunchAgent.
        }

        return writeLaunchAgentPlist()
    }

    private static func disable() -> Bool {
        if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
            try? SMAppService.mainApp.unregister()
        }
        removeLaunchAgentPlist()
        try? FileManager.default.removeItem(at: legacyLaunchAgentURL)
        return !isEnabled
    }

    private static func writeLaunchAgentPlist() -> Bool {
        guard let executablePath = Bundle.main.executablePath else {
            return false
        }

        let plist: [String: Any] = [
            "Label": agentLabel,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive"
        ]

        do {
            try FileManager.default.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(
                fromPropertyList: plist,
                format: .xml,
                options: 0
            )
            try data.write(to: launchAgentURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func removeLaunchAgentPlist() {
        try? FileManager.default.removeItem(at: launchAgentURL)
    }
}
