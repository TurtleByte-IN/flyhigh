import AppKit
import Capture
import Clocks
import CoreGraphics
import Foundation
import Hands
import Synchronization

/// The real screen: Capture's stream of one display, behind the loop's `Eyes`.
public final class ScreenEyes: Eyes {
    /// What the user chose to share, read when capture opens.
    public struct Sharing: Sendable, Equatable {
        /// What is in the picture.
        public enum Scope: Sendable, Equatable {
            /// The whole display.
            case everything
            /// One app the user chose, and nothing else, wherever the task goes.
            case application(bundleIdentifier: String)
            /// The app the task works in, and nothing else: the app in front, which the live
            /// map follows. The picture moves with the task from app to app. This is the choice
            /// of a user who chose no app.
            case appInFront

            /// What Capture is asked for while the task works in `app`. `nil` when the app in
            /// front gives nothing to look at: no app is known, or it is FlyHigh itself.
            public func stream(following app: SeenApp?) -> ScreenStream.Scope? {
                switch self {
                case .everything: return .everything
                case .application(let bundleIdentifier): return .application(bundleIdentifier: bundleIdentifier)
                case .appInFront:
                    guard let app, app.processIdentifier > 0, app.processIdentifier != getpid() else { return nil }
                    return .process(app.processIdentifier)
                }
            }
        }

        public var settings: CaptureSettings
        public var scope: Scope

        public init(settings: CaptureSettings = CaptureSettings(defaults: .standard), scope: Scope = .everything) {
            self.settings = settings
            self.scope = scope
        }
    }

    /// In front-app sharing: the stream's configuration but for its app, kept from `open` so
    /// that `follow` can start the stream or move it to another app.
    private struct Following {
        var configuration: ScreenStream.Configuration
        /// An app ScreenCaptureKit did not list when last asked: it is not waited for again.
        var unlisted: pid_t?
    }

    private let sharing: @Sendable () -> Sharing
    private let question: @Sendable () -> Bool
    private let stream = Mutex<ScreenStream?>(nil)
    private let following = Mutex<Following?>(nil)

    /// - Parameter questionMayBeDue: whether macOS's screen recording question may come at the
    ///   next capture; by default what this app knows of it (`ScreenRecordingReminder`).
    public init(
        sharing: @escaping @Sendable () -> Sharing = { Sharing() },
        questionMayBeDue: @escaping @Sendable () -> Bool = {
            ScreenRecordingReminder(defaults: .standard).isDue(at: Date())
        }
    ) {
        self.sharing = sharing
        self.question = questionMayBeDue
    }

    public var ownWindowsHidden: Bool {
        stream.withLock { $0?.ownWindowsHidden ?? false }
    }

    public var questionMayBeDue: Bool { question() }

    /// Starts the stream. When macOS's question may be due, it also waits until the question
    /// shows, for at most three seconds, so that the first turn's check for permission prompts
    /// finds it and the task holds until it is answered; and notes whether macOS asked, so
    /// the next task opens capture ahead again.
    public func open(longEdge: @Sendable (Int, Int, Int) -> Int) async throws(EyesError) {
        guard stream.withLock({ $0 == nil }), following.withLock({ $0 == nil }) else { return }
        guard ScreenRecordingPermission.isGranted else { throw .notPermitted }
        var sharing = sharing()
        // The display under the pointer is the one the user is working on.
        let pointer = InputPoster.pointerLocation
        let display = Display.containing(pointer) ?? Display.all.first { $0.isMain }
        if let display {
            sharing.settings.longEdge = longEdge(
                Int(display.frame.width * display.scale), Int(display.frame.height * display.scale),
                sharing.settings.longEdge
            )
        }
        let due = question()
        let before = due ? ScreenRecordingQuestion.alerts() : []
        let taken = Date()
        var configuration = ScreenStream.Configuration(settings: sharing.settings, displayID: display?.id)
        guard sharing.scope != .appInFront else {
            following.withLock { $0 = Following(configuration: configuration) }
            // The app in front as the task starts. The loop moves the picture on with `follow`
            // each turn, and that also starts it when this app gives nothing to look at yet.
            let front = NSWorkspace.shared.frontmostApplication.map {
                SeenApp(processIdentifier: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier, name: $0.localizedName)
            }
            do {
                try await follow(front)
            } catch {
                // Asked again at the first turn, unless capture did not answer: a second wait
                // for it would only make the task fail later.
                if error == .notAnswering { throw error }
            }
            if due, stream.withLock({ $0 != nil }) { _ = await ScreenRecordingQuestion.learn(before: before, taken: taken) }
            return
        }
        configuration.scope = sharing.scope.stream(following: nil) ?? .everything
        do {
            try await start(configuration)
            if due { _ = await ScreenRecordingQuestion.learn(before: before, taken: taken) }
        } catch let error as CaptureError {
            throw Self.error(error, sharing: sharing)
        } catch {
            throw .failed(error.localizedDescription)
        }
    }

    public func follow(_ app: SeenApp?) async throws(EyesError) {
        guard let kept = following.withLock({ $0 }),
              let app, let scope = Sharing.Scope.appInFront.stream(following: app)
        else { return }
        let current = stream.withLock { $0 }
        if let current, current.configuration.scope == scope { return }
        var configuration = kept.configuration
        configuration.scope = scope
        // ScreenCaptureKit lists an app only about 200 ms after its first window appears, so an
        // app the task just opened is waited for, once.
        let attempts = kept.unlisted == app.processIdentifier ? 1 : 10
        for attempt in 1...attempts {
            do {
                if let current {
                    try await current.reconfigure(configuration)
                    // Closed while it was being moved: nobody holds it any more.
                    if stream.withLock({ $0 !== current }) { await current.stop() }
                } else {
                    try await start(configuration)
                    // Closed while it was starting: stop what nobody holds.
                    if following.withLock({ $0 == nil }) { await close() }
                }
                following.withLock { $0?.unlisted = nil }
                return
            } catch CaptureError.applicationNotRunning {
                if attempt < attempts { try? await Task.sleep(for: .milliseconds(100)) }
            } catch let error as CaptureError {
                await drop(current)
                throw Self.error(error, sharing: Sharing(settings: configuration.settings, scope: .appInFront))
            } catch {
                await drop(current)
                throw .failed(error.localizedDescription)
            }
        }
        following.withLock { $0?.unlisted = app.processIdentifier }
        // The picture stays on the app the task was in before, which was shared already; the
        // next turn asks again.
        guard current == nil else { return }
        throw .failed("\(app.name ?? "The app in front") shows no window to look at.")
    }

    /// A stream that could not be moved to another app may capture nothing any more, yet says
    /// it shows that app: it is let go, so the next `follow` or `open` starts afresh (FLY-84).
    private func drop(_ failed: ScreenStream?) async {
        guard let failed else { return }
        let held = stream.withLock { current -> Bool in
            guard current === failed else { return false }
            current = nil
            return true
        }
        if held { await failed.stop() }
    }

    /// Starts a stream, unless one was started meanwhile.
    private func start(_ configuration: ScreenStream.Configuration) async throws {
        let opened = try await ScreenStream.start(configuration)
        let earlier = stream.withLock { current -> ScreenStream? in
            defer { if current == nil { current = opened } }
            return current
        }
        if earlier != nil { await opened.stop() }
    }

    private static func error(_ error: CaptureError, sharing: Sharing) -> EyesError {
        switch error {
        case .screenRecordingNotGranted: return .notPermitted
        case .notAnswering: return .notAnswering
        case .applicationNotRunning:
            if case .application(let identifier) = sharing.scope { return .sharedAppNotRunning(identifier) }
            return .failed("The app to share is not running.")
        default: return ScreenRecordingPermission.isGranted ? .failed("\(error)") : .notPermitted
        }
    }

    public func frame(after: Instant?, patience: Duration, masking: [CGRect]) async throws(EyesError) -> SeenFrame {
        guard let stream = stream.withLock({ $0 }) else { throw .failed("The screen is not being watched.") }
        var captured: CapturedFrame?
        if let after {
            captured = try? await stream.nextFrame(arrivingAfter: after, timeout: patience)
        }
        if captured == nil { captured = stream.latestFrame }
        if captured == nil {
            // A stream just opened has no frame yet; its first ones arrive whatever the screen does.
            captured = try? await stream.nextFrame(arrivingAfter: Instant(nanoseconds: 0), timeout: .seconds(3))
        }
        guard let captured else {
            throw ScreenRecordingPermission.isGranted ? .failed("No picture of the screen arrived.") : .notPermitted
        }
        do {
            let still = try captured.encoded(masking: masking)
            return SeenFrame(
                data: still.data, mediaType: still.mimeType, pixelWidth: still.geometry.pixelWidth,
                pixelHeight: still.geometry.pixelHeight, screenRect: still.geometry.screenRect,
                captured: still.captured, ready: still.ready
            )
        } catch {
            throw .failed("\(error)")
        }
    }

    public func close() async {
        following.withLock { $0 = nil }
        let open = stream.withLock { current -> ScreenStream? in
            defer { current = nil }
            return current
        }
        await open?.stop()
    }
}
