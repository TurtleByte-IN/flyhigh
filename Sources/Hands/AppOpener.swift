import AppKit

/// Launches an app, or brings it forward when it is already running, or opens a link or a
/// file in the app macOS opens it with: the `open` command.
///
/// Links and files were decided by Tilak on 18 December 2026: every link works, settings
/// pages, web addresses and files alike (FLY-39). Safety judges where one leads before it is
/// opened; `application(opening:)` tells the loop which app that is.
public enum AppOpener {
    enum Failure: Error, Equatable {
        case notFound
        /// Several apps share the name or bundle identifier; their paths.
        case ambiguous([String])
        case didNotOpen(String)
        /// A link or file that no app on this Mac opens.
        case noAppOpens
    }

    /// What `open` was given, read.
    enum Target: Equatable {
        /// An app's name, bundle identifier or bundle path.
        case app(String)
        /// A link with a scheme (`https:`, `x-apple.systempreferences:`, `mailto:`), or a file
        /// that is not an app, by path or `file:` link.
        case document(URL)
    }

    /// A link is a word with a scheme before its first colon; app names and bundle identifiers
    /// have none. A path that is not an app bundle is a file to open.
    static func target(_ name: String) -> Target {
        if name.hasPrefix("/") || name.hasPrefix("~") {
            let url = URL(fileURLWithPath: (name as NSString).expandingTildeInPath)
            return url.pathExtension.lowercased() == "app" ? .app(name) : .document(url)
        }
        if let colon = name.firstIndex(of: ":"), colon != name.startIndex,
           name[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }),
           name.first?.isLetter == true, let url = URL(string: name), url.scheme != nil {
            if url.isFileURL, url.pathExtension.lowercased() == "app" { return .app(url.path) }
            return .document(url)
        }
        return .app(name)
    }

    /// The app `open` would bring forward for this name, link or path, without opening it:
    /// for Safety to judge, as `ProposedAction.targetBundleIdentifier`. For a link or a file,
    /// the app macOS opens it with. `nil` when none is found.
    @MainActor
    public static func application(opening name: String) -> (bundleIdentifier: String?, name: String)? {
        let workspace = NSWorkspace.shared
        let url: URL
        switch target(name) {
        case .document(let document):
            guard let handler = workspace.urlForApplication(toOpen: document) else { return nil }
            url = handler
        case .app(let app):
            if let running = running(app, workspace: workspace) {
                return (running.bundleIdentifier, running.localizedName ?? app)
            }
            guard let located = try? locate(app, lowered: app.lowercased(), workspace: workspace) else { return nil }
            url = located
        }
        return (Bundle(url: url)?.bundleIdentifier, FileManager.default.displayName(atPath: url.path))
    }

    /// `name` is an app's name, its bundle identifier or the path of its bundle, or a link or
    /// a file to open. Returns the process that came forward.
    @MainActor
    static func open(_ name: String) async throws(Failure) -> pid_t {
        let workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        let app: String
        switch target(name) {
        case .document(let url):
            if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) { throw .notFound }
            guard workspace.urlForApplication(toOpen: url) != nil else { throw .noAppOpens }
            do {
                return try await workspace.open(url, configuration: configuration).processIdentifier
            } catch {
                throw .didNotOpen(error.localizedDescription)
            }
        case .app(let named):
            app = named
        }

        // Already running: bring it forward. That is all `open` means for a running app.
        if let running = running(app, workspace: workspace) {
            if running.isHidden { running.unhide() }
            // Opening a running app's bundle brings it forward even when the asking app is not
            // in front, which a plain activation request no longer does since macOS 14.
            if let bundle = running.bundleURL, bundle.pathExtension == "app" {
                do {
                    return try await workspace.openApplication(at: bundle, configuration: configuration).processIdentifier
                } catch {
                    throw .didNotOpen(error.localizedDescription)
                }
            }
            guard running.activate(options: [.activateAllWindows]) else {
                throw .didNotOpen("macOS did not bring \(app) forward.")
            }
            return running.processIdentifier
        }

        let url = try locate(app, lowered: app.lowercased(), workspace: workspace)
        do {
            return try await workspace.openApplication(at: url, configuration: configuration).processIdentifier
        } catch {
            throw .didNotOpen(error.localizedDescription)
        }
    }

    @MainActor
    private static func running(_ name: String, workspace: NSWorkspace) -> NSRunningApplication? {
        let lowered = name.lowercased()
        return workspace.runningApplications.first { app in
            app.activationPolicy != .prohibited && (
                app.localizedName?.lowercased() == lowered || app.bundleIdentifier?.lowercased() == lowered
                    || app.bundleURL?.path == name || app.executableURL?.lastPathComponent.lowercased() == lowered
            )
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
