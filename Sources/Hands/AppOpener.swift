import AppKit

/// Launches an app, or brings it forward when it is already running: the `open` command.
enum AppOpener {
    enum Failure: Error, Equatable {
        case notFound
        /// Several apps share the name or bundle identifier; their paths.
        case ambiguous([String])
        case didNotOpen(String)
    }

    /// `name` is an app's name, its bundle identifier or the path of its bundle. Returns the
    /// process that came forward.
    @MainActor
    static func open(_ name: String) async throws(Failure) -> pid_t {
        let workspace = NSWorkspace.shared
        let lowered = name.lowercased()

        // Already running: bring it forward. That is all `open` means for a running app.
        let running = workspace.runningApplications.filter { app in
            app.activationPolicy != .prohibited && (
                app.localizedName?.lowercased() == lowered || app.bundleIdentifier?.lowercased() == lowered
                    || app.bundleURL?.path == name || app.executableURL?.lastPathComponent.lowercased() == lowered
            )
        }
        if let app = running.first {
            if app.isHidden { app.unhide() }
            // Opening a running app's bundle brings it forward even when the asking app is not
            // in front, which a plain activation request no longer does since macOS 14.
            if let bundle = app.bundleURL, bundle.pathExtension == "app" {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do {
                    return try await workspace.openApplication(at: bundle, configuration: configuration).processIdentifier
                } catch {
                    throw .didNotOpen(error.localizedDescription)
                }
            }
            guard app.activate(options: [.activateAllWindows]) else {
                throw .didNotOpen("macOS did not bring \(name) forward.")
            }
            return app.processIdentifier
        }

        let url = try locate(name, lowered: lowered, workspace: workspace)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            return try await workspace.openApplication(at: url, configuration: configuration).processIdentifier
        } catch {
            throw .didNotOpen(error.localizedDescription)
        }
    }

    @MainActor
    private static func locate(_ name: String, lowered: String, workspace: NSWorkspace) throws(Failure) -> URL {
        if name.hasPrefix("/") || name.hasPrefix("~") {
            let url = URL(fileURLWithPath: (name as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { throw .notFound }
            return url
        }
        let byIdentifier = workspace.urlsForApplications(withBundleIdentifier: name)
        if byIdentifier.count > 1 { throw .ambiguous(byIdentifier.map(\.path)) }
        if let url = byIdentifier.first { return url }

        let wanted = lowered.hasSuffix(".app") ? String(lowered.dropLast(4)) : lowered
        var matches: [URL] = []
        for folder in applicationFolders {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            for url in contents where url.pathExtension == "app" {
                let fileName = url.deletingPathExtension().lastPathComponent.lowercased()
                if fileName == wanted || FileManager.default.displayName(atPath: url.path).lowercased() == wanted
                    || FileManager.default.displayName(atPath: url.path).lowercased() == wanted + ".app" {
                    matches.append(url)
                }
            }
        }
        if matches.count > 1 { throw .ambiguous(matches.map(\.path)) }
        guard let url = matches.first else { throw .notFound }
        return url
    }

    private static var applicationFolders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Library/CoreServices"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
        ]
    }
}
