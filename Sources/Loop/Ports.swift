import Clocks
import Commands
import CoreGraphics
import Foundation
import Hands
import Safety

// What the loop needs of the other modules, as plain protocols and values. `TaskLoop` talks
// only to these, so it runs in a test with a scripted model, scripted hands and a scripted
// screen. The real ones are under `Live/`: thin adapters over Capture, Hands, Overlay and the
// window server, with no decisions in them.

// MARK: - Seeing

/// One picture of the screen, encoded and ready to send, with where it lies on the screen.
public struct SeenFrame: Sendable, Equatable {
    public var data: Data
    public var mediaType: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The part of the screen the picture shows, in global display coordinates.
    public var screenRect: CGRect
    /// When the frame arrived from the screen.
    public var captured: Instant
    /// When its encoded picture was ready.
    public var ready: Instant

    public init(
        data: Data, mediaType: String, pixelWidth: Int, pixelHeight: Int, screenRect: CGRect, captured: Instant,
        ready: Instant
    ) {
        self.data = data
        self.mediaType = mediaType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.screenRect = screenRect
        self.captured = captured
        self.ready = ready
    }
}

/// Why no frame could be had.
public enum EyesError: Error, Sendable, Equatable {
    /// The Screen Recording permission is missing or was taken away.
    case notPermitted
    /// The app the user chose to share is not running.
    case sharedAppNotRunning(String)
    /// The screen gave no picture. Holds the system's own words.
    case failed(String)
    /// macOS's screen capture did not answer in time when asked to start or move capture.
    /// The capture held nothing afterwards: the next `open` starts afresh.
    case notAnswering
}

/// The screen, as the loop sees it.
public protocol Eyes: Sendable {
    /// Starts capture. Called once per task, after the overlay is open.
    /// - Parameter longEdge: the longest edge the model in use takes, for a display of the
    ///   given native size in pixels. `nil` leaves the user's setting alone.
    func open(longEdge: @Sendable (_ nativeWidth: Int, _ nativeHeight: Int, _ wanted: Int) -> Int) async throws(EyesError)
    /// The app the task works in now, from the live map, told before every frame. Where the
    /// user chose no app to share, the picture shows this app alone and moves along with it.
    func follow(_ app: SeenApp?) async throws(EyesError)
    /// Whether FlyHigh's own windows are left out of the picture. No frame is sent while this
    /// is `false`.
    var ownWindowsHidden: Bool { get }
    /// Whether opening capture now may bring macOS's screen recording question, an alert that
    /// takes the keyboard. `prepare()` does not open capture then: a person is typing (FLY-57).
    var questionMayBeDue: Bool { get }
    /// The newest frame, with `masking` painted black. With `after`, the first frame that
    /// arrived after that instant, waited for up to `patience`; a still screen sends none, and
    /// the newest frame is then given.
    func frame(after: Instant?, patience: Duration, masking: [CGRect]) async throws(EyesError) -> SeenFrame
    func close() async
}

// MARK: - The live map

public struct SeenApp: Sendable, Equatable {
    public var processIdentifier: Int32
    public var bundleIdentifier: String?
    public var name: String?

    public init(processIdentifier: Int32, bundleIdentifier: String?, name: String?) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }
}

/// One element of the live map, as far as the loop reads it.
public struct SeenElement: Sendable, Equatable {
    public var id: ElementID
    public var role: String
    public var name: String
    public var frame: CGRect
    public var isSecure: Bool
    public var isFocused: Bool
    /// Lower is nearer the user: an open menu before a dialog before a window.
    public var layer: Int
    public var opensPart: String?

    public init(
        id: ElementID, role: String, name: String, frame: CGRect, isSecure: Bool = false, isFocused: Bool = false,
        layer: Int = 2, opensPart: String? = nil
    ) {
        self.id = id
        self.role = role
        self.name = name
        self.frame = frame
        self.isSecure = isSecure
        self.isFocused = isFocused
        self.layer = layer
        self.opensPart = opensPart
    }
}

/// The live map at one moment.
public struct SeenMap: Sendable, Equatable {
    /// Goes up with every change; names this map to the hands.
    public var version: UInt64
    public var app: SeenApp?
    public var elements: [SeenElement]

    public init(version: UInt64 = 0, app: SeenApp? = nil, elements: [SeenElement] = []) {
        self.version = version
        self.app = app
        self.elements = elements
    }

    public func element(_ id: ElementID) -> SeenElement? {
        elements.first { $0.id == id }
    }

    /// The element a click at `point` lands on: the smallest one there, in the nearest layer.
    public func element(at point: CGPoint) -> SeenElement? {
        elements.filter { $0.frame.contains(point) }.min {
            ($0.layer, $0.frame.width * $0.frame.height) < ($1.layer, $1.frame.width * $1.frame.height)
        }
    }

    public var focused: SeenElement? {
        elements.first(where: \.isFocused)
    }

    /// The rectangles of password fields, which are masked before a frame leaves the Mac.
    public var secureFrames: [CGRect] {
        elements.filter(\.isSecure).map(\.frame)
    }
}

// MARK: - Acting

/// What became of one line handed to the hands.
public struct ActionResult: Sendable, Equatable {
    public var failure: CommandFailure?
    /// The app took an accessibility action and did not answer in time.
    public var isUnconfirmed: Bool
    /// When the first input was posted or the action was sent. `nil` when nothing was.
    public var started: Instant?
    public var finished: Instant

    public init(failure: CommandFailure? = nil, isUnconfirmed: Bool = false, started: Instant? = nil, finished: Instant = .now) {
        self.failure = failure
        self.isUnconfirmed = isUnconfirmed
        self.started = started
        self.finished = finished
    }
}

/// The live map and the command runner.
public protocol HandsPort: Sendable {
    /// The live map now, without walking the app.
    func map() async -> SeenMap
    /// The lines the model is given for a map this port handed out, in the numbers of `mapping`.
    func lines(of map: SeenMap, in mapping: FrameMapping) async -> [String]
    /// Starts a reply tied to the frame and the map the model was sent.
    func beginReply(mapping: FrameMapping, shown: SeenMap) async
    /// Runs one line. `command` is `nil` for a line the grammar rejected: it is recorded as
    /// failed with the parser's own words.
    func run(line: String, command: Command?) async -> ActionResult
    /// Records that a line must not run, and fails the reply: the rest is skipped and
    /// everything held is let go.
    func refuse(line: String, reason: String) async
    /// Ends the reply. Returns what was let go when a line failed, by the grammar's names.
    func finishReply() async -> [String]
    /// Stops what is running and lets go of everything held.
    func stop() async
}

// MARK: - What is around the action

/// What the loop asks about the Mac just before an action is judged. Every answer is read at
/// that moment, never taken from the picture the model was sent.
public protocol Surroundings: Sendable {
    /// The app that has the keyboard.
    func frontApp() -> SeenApp?
    /// The app whose window is under a screen point.
    func app(at point: CGPoint) -> SeenApp?
    /// The part of an app that is showing, by the app's own identifier; `nil` when it cannot
    /// be told or the app's parts are not told apart.
    func part(of app: SeenApp) -> String?
    func isRunning(_ app: SeenApp) -> Bool
    /// Which macOS permission prompts are on screen.
    func prompts() -> PromptsShowing
    /// The first lines of a prompt on screen, for the user only. Never sent to the model.
    func promptWords() -> String?
    /// Returns once no prompt is on screen. Throws only when the task is cancelled.
    func whenPromptsClear() async throws
    /// What an action lands on in Notification Center: at a point, or with keys (`nil`).
    func notification(at point: CGPoint?) -> NotificationLanding
    /// The keys of a named system shortcut, by the grammar's names; `nil` when unknown or off.
    func hotkeyChord(named name: String) -> [String]?
    /// The app `open` would bring forward for an app's name, a link or a file, without opening
    /// anything: for a link or a file, the app macOS opens it with. `nil` when none is found.
    func appOpening(_ target: String) async -> SeenApp?
    /// Which of the permissions FlyHigh cannot work without are missing now.
    func missingPermissions() -> [Permission]
}

public enum Permission: String, Sendable, Equatable {
    case screenRecording, accessibility
}

// MARK: - Showing

/// The pointer and drawings over the screen. Answers belong to the task result.
public protocol Showing: Sendable {
    /// Opens the overlay. Called before capture starts, so the screen stream leaves it out.
    func open() async
    /// The password fields on screen changed; `nil` means not known, which hides everything.
    func secure(_ fields: [CGRect]?) async
    /// A drawing line of the model, in the numbers of `mapping`. Throws the reason when the
    /// line cannot be drawn.
    func draw(line: String, mapping: FrameMapping, elements: [SeenElement]) async throws
    /// The task waits (for a pause to end, for a prompt), or the user has taken over.
    func pointer(_ state: PointerState) async
    func close() async
}

public enum PointerState: Sendable, Equatable {
    case waiting, paused, hidden
}

/// A drawing line that could not be drawn, with the words the model is told.
public struct DrawingRefusal: Error, Sendable, Equatable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

// MARK: - The user's own input

/// Something the user did with the pointer or the keyboard themselves, never an event FlyHigh
/// posted and never one aimed at FlyHigh's own windows.
public struct UserEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case pointerMoved(dx: Double, dy: Double)
        case click
        case scroll
        case key
        case escape
    }

    public var kind: Kind
    public var at: Instant

    public init(_ kind: Kind, at: Instant = .now) {
        self.kind = kind
        self.at = at
    }
}

// MARK: - Time

/// The time the loop judges by: when the user's input stops holding an action back, when a
/// pause runs out, when listening goes quiet, how long a word or a reply is waited for. The
/// instants it compares with the user's input and speech come from here too, so a test that
/// holds the clock still decides every one of them, however slow the machine is.
public protocol LoopClock: Sendable {
    var now: Instant { get }
    /// Returns once `duration` has passed on this clock; throws when the task is cancelled.
    func sleep(for duration: Duration) async throws
}

/// The Mac's uptime clock, on which Hands and Hearing stamp the user's input and speech.
public struct UptimeClock: LoopClock {
    public init() {}

    public var now: Instant { .now }

    /// `Task.sleep` waits on another clock, which runs on while the uptime clock stands still:
    /// a 1 s sleep returned after 0.59 s of uptime (FLY-86, "What we learnt"). So it sleeps
    /// again for what is left, until the uptime clock has moved on by `duration`.
    public func sleep(for duration: Duration) async throws {
        let (seconds, attoseconds) = duration.components
        let nanoseconds = UInt64(max(seconds, 0)) * 1_000_000_000 + UInt64(max(attoseconds, 0) / 1_000_000_000)
        let until = Instant(nanoseconds: Instant.now.nanoseconds + nanoseconds)
        while case let now = Instant.now, now < until {
            try await Task.sleep(nanoseconds: until.nanoseconds - now.nanoseconds)
        }
    }
}
