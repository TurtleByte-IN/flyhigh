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
        public var settings: CaptureSettings
        public var scope: ScreenStream.Scope

        public init(settings: CaptureSettings = CaptureSettings(defaults: .standard), scope: ScreenStream.Scope = .everything) {
            self.settings = settings
            self.scope = scope
        }
    }

    private let sharing: @Sendable () -> Sharing
    private let question: @Sendable () -> Bool
    private let stream = Mutex<ScreenStream?>(nil)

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
        guard stream.withLock({ $0 == nil }) else { return }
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
        do {
            let opened = try await ScreenStream.start(ScreenStream.Configuration(
                settings: sharing.settings, displayID: display?.id, scope: sharing.scope
            ))
            let earlier = stream.withLock { current -> ScreenStream? in
                defer { if current == nil { current = opened } }
                return current
            }
            if earlier != nil { await opened.stop() }
            if due { _ = await ScreenRecordingQuestion.learn(before: before, taken: taken) }
        } catch let error as CaptureError {
            throw Self.error(error, sharing: sharing)
        } catch {
            throw .failed(error.localizedDescription)
        }
    }

    private static func error(_ error: CaptureError, sharing: Sharing) -> EyesError {
        switch error {
        case .screenRecordingNotGranted: return .notPermitted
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
        let open = stream.withLock { current -> ScreenStream? in
            defer { current = nil }
            return current
        }
        await open?.stop()
    }
}
