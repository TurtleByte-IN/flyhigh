import AppKit
import ApplicationServices
import Synchronization

/// A window on screen that belongs to a process which shows macOS's permission prompts.
public struct PermissionPromptWindow: Sendable, Equatable {
    /// The process, by bundle identifier or, without one, by the name of its executable:
    /// what `Safety.PromptsShowing.showing` takes.
    public let host: String
    public let processIdentifier: Int32
    /// In global display coordinates: points, origin at the top left of the main display.
    public let frame: CGRect
}

/// Which permission prompts are on screen. Safety refuses every action unless this is `none`.
public enum PromptWindows: Sendable, Equatable {
    case none
    case showing([PermissionPromptWindow])
    /// The windows on screen could not be read, or the owner of one could not be told. Safety
    /// treats it as a prompt showing.
    case unknown
}

/// Tells whether macOS is showing a permission prompt. It reads; it never acts.
///
/// A prompt is a window of another process, not of the app FlyHigh works in, so the live map
/// does not hold it. It is found in the window server's list of what is on screen, by the
/// process that owns the window. Which processes count is Safety's list
/// (`Safety.PermissionPrompts.hostNames`), handed in: Hands keeps none.
///
/// `CGWindowListCopyWindowInfo` with `optionOnScreenOnly` lists "all windows that are currently
/// onscreen", each with `kCGWindowOwnerPID`, `kCGWindowBounds` and `kCGWindowAlpha`, and
/// "returns NULL" when called "from outside of a GUI security session or when no window
/// server is running"
/// (https://developer.apple.com/documentation/coregraphics/cgwindowlistcopywindowinfo(_:_:)).
/// Those three need no Screen Recording permission; a window's name does, and is not read.
/// The bounds are "specified in screen space, where the origin is in the upper-left corner of
/// the main display" (https://developer.apple.com/documentation/coregraphics/kcgwindowbounds).
///
/// Measured on a Mac17,8, macOS 27.2.1, 17 December 2026, with 22 windows of 16 processes on
/// screen: one read took 0.30 to 0.36 ms (p50) and 0.58 to 0.80 ms (p95) in three runs of
/// `make bench ARGS='safety'`. Naming the 16 owners with `NSRunningApplication` took 0.49 ms
/// in a test tool, so a name is remembered and only `proc_pidpath` (0.02 ms for all) is asked
/// again.
public enum PermissionPromptWatch {
    /// The prompts on screen now: for the moment just before an action is judged.
    ///
    /// - Parameter hosts: lowercased bundle identifiers and process names of the processes
    ///   that show prompts.
    public static func showingNow(hosts: Set<String>) -> PromptWindows {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        return prompts(in: list.map { $0.map(ScreenWindow.init) }, hosts: hosts, owner: owner(of:))
    }

    /// Returns once no prompt is on screen: what the loop waits on after it stopped for one.
    /// The window server sends no notice of another process's window closing, so this asks
    /// again every `interval`. Throws when the task is cancelled.
    public static func whenClear(hosts: Set<String>, checkingEvery interval: Duration = .milliseconds(250)) async throws {
        while showingNow(hosts: hosts) != .none {
            try await Task.sleep(for: interval)
        }
    }

    /// The prompt's own words, for showing to the user, who is asked to answer it: its first
    /// few lines of text, read through accessibility. `nil` when it has none or did not answer.
    ///
    /// Untrusted, like all text on the screen: any process can raise an alert with any words.
    /// It is never sent to the model and never read as an instruction.
    public static func words(of prompt: PermissionPromptWindow) -> String? {
        let application = AXElement.application(prompt.processIdentifier)
        let windows = application.elements(kAXWindowsAttribute) ?? []
        // The window whose frame is the prompt's, or the only one.
        let window = windows.first { window in
            let (values, error) = window.values([kAXPositionAttribute, kAXSizeAttribute])
            guard error == .success, let origin = AXElement.point(values[0]), let size = AXElement.size(values[1])
            else { return false }
            return CGRect(origin: origin, size: size).intersects(prompt.frame)
        } ?? (windows.count == 1 ? windows[0] : nil)
        return window.flatMap { words(in: $0) }
    }

    // MARK: - Reading the window list

    /// What is used of one entry of the window list. A field is `nil` when the entry lacks it.
    struct ScreenWindow: Sendable, Equatable {
        var processIdentifier: Int32?
        var frame: CGRect?
        var alpha: Double?

        init(processIdentifier: Int32?, frame: CGRect?, alpha: Double? = 1) {
            self.processIdentifier = processIdentifier
            self.frame = frame
            self.alpha = alpha
        }

        init(_ entry: [String: Any]) {
            processIdentifier = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            frame = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue
        }
    }

    /// Who owns a window, as far as it can be told.
    struct Owner: Sendable, Equatable {
        var bundleIdentifier: String?
        var executableName: String?
    }

    /// `windows` is `nil` when the list could not be read. A window that cannot be seen (no
    /// size, or fully transparent) is nobody's prompt. One whose owner cannot be told may be
    /// one, so the answer is then `unknown`, unless a prompt is found anyway.
    static func prompts(in windows: [ScreenWindow]?, hosts: Set<String>, owner: (Int32) -> Owner?) -> PromptWindows {
        guard let windows else { return .unknown }
        var found: [PermissionPromptWindow] = []
        var untold = false
        var owners: [Int32: Owner?] = [:]
        for window in windows {
            guard let pid = window.processIdentifier, let frame = window.frame, let alpha = window.alpha else {
                untold = true
                continue
            }
            guard alpha > 0, frame.width >= 1, frame.height >= 1 else { continue }
            let known = owners[pid] ?? owner(pid)
            owners[pid] = .some(known)
            guard let known, known.bundleIdentifier != nil || known.executableName != nil else {
                untold = true
                continue
            }
            let names = [known.bundleIdentifier, known.executableName].compactMap { $0 }
            guard names.contains(where: { hosts.contains($0.lowercased()) }) else { continue }
            found.append(PermissionPromptWindow(host: names[0], processIdentifier: pid, frame: frame))
        }
        if !found.isEmpty { return .showing(found) }
        return untold ? .unknown : .none
    }

    // MARK: - Naming a process

    /// Owners already named, by process identifier, each with the executable path it had: a
    /// process identifier is used again after its process ended, and the path tells.
    private static let named = Mutex<[Int32: (path: String, owner: Owner)]>([:])
    private static let mostNamed = 512

    /// `proc_pidpath` gives the executable of any process (`libproc.h`);
    /// `NSRunningApplication.bundleIdentifier` "indicates the CFBundleIdentifier of the
    /// application"
    /// (https://developer.apple.com/documentation/appkit/nsrunningapplication/bundleidentifier).
    static func owner(of pid: Int32) -> Owner? {
        var buffer = [UInt8](repeating: 0, count: 4096)  // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(decoding: buffer[..<Int(length)], as: UTF8.self) : nil
        if let path, let kept = named.withLock({ $0[pid] }), kept.path == path { return kept.owner }

        let identifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let name = path.flatMap { $0.split(separator: "/").last.map(String.init) }
        guard identifier != nil || name != nil else { return nil }
        let owner = Owner(bundleIdentifier: identifier, executableName: name)
        if let path {
            named.withLock {
                if $0.count >= mostNamed { $0.removeAll(keepingCapacity: true) }
                $0[pid] = (path, owner)
            }
        }
        return owner
    }

    // MARK: - Reading a prompt's words

    static let wordsDepth = 4
    static let mostTexts = 3
    static let mostElements = 40
    static let longestWords = 400

    /// The first few static texts of a window, in the order the app lists them.
    static func words<Node: PromptNode>(in window: Node) -> String? {
        var texts: [String] = []
        var budget = mostElements
        collect(from: window, depth: 0, into: &texts, budget: &budget)
        let joined = texts.joined(separator: "\n")
        return joined.isEmpty ? nil : String(joined.prefix(longestWords))
    }

    private static func collect<Node: PromptNode>(from node: Node, depth: Int, into texts: inout [String], budget: inout Int) {
        guard budget > 0, texts.count < mostTexts else { return }
        budget -= 1
        guard let (role, value) = node.roleAndText else {
            // No answer: stop asking.
            budget = 0
            return
        }
        if role == kAXStaticTextRole {
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { texts.append(text) }
            return
        }
        guard depth < wordsDepth else { return }
        for child in node.promptChildren {
            collect(from: child, depth: depth + 1, into: &texts, budget: &budget)
        }
    }
}

/// What reading a prompt's words needs of an accessibility element, so the reading can be
/// tested against a tree that is not an app.
protocol PromptNode {
    /// `nil` when the app did not answer.
    var roleAndText: (role: String?, text: String?)? { get }
    var promptChildren: [Self] { get }
}

extension AXElement: PromptNode {
    var roleAndText: (role: String?, text: String?)? {
        let (values, error) = values([kAXRoleAttribute, kAXValueAttribute])
        guard error == .success else { return nil }
        return (values[0] as? String, values[1] as? String)
    }

    var promptChildren: [AXElement] { elements(kAXChildrenAttribute) ?? [] }
}
