import AppKit
import Clocks
import Commands
import CoreGraphics
import Foundation
import Safety

/// A sample app that FlyHigh's setup draws in its own window, for the two practice tasks.
///
/// A real task never sees or touches FlyHigh's own windows: `ScreenEyes` leaves them out of
/// every picture and `RealHands` maps other apps. The practice needs the opposite for one small
/// area, so it gets parts of its own that know nothing but this surface: `PracticeEyes` draws
/// only the sample, from its own view, and `PracticeHands` acts only on the sample's elements.
/// Only setup makes them (`LoopParts.practice`); a real task is always given the live parts.
@MainActor public protocol PracticeSurface: AnyObject, Sendable {
    /// Where the sample is, in global display coordinates; `nil` while it is not on screen.
    var screenRect: CGRect? { get }
    /// What can be acted on. An id is never given to another thing.
    var elements: [PracticeElement] { get }
    /// Goes up with every change of the sample.
    var version: UInt64 { get }
    /// A picture of the sample alone, covering `screenRect`.
    func picture() -> CGImage?
    /// A click landed on the element with this id.
    func click(_ id: UInt32)
    /// Text typed at the element that has the keyboard. `false` when none has it.
    func type(_ text: String) -> Bool
}

/// One thing in the sample that can be acted on.
public struct PracticeElement: Sendable, Equatable {
    public var id: UInt32
    /// A word of the live map: `checkbox`, `textarea`, `button`.
    public var role: String
    public var name: String
    /// In global display coordinates: points, origin at the top left of the main display.
    public var frame: CGRect
    public var isFocused: Bool

    public init(id: UInt32, role: String, name: String, frame: CGRect, isFocused: Bool = false) {
        self.id = id
        self.role = role
        self.name = name
        self.frame = frame
        self.isFocused = isFocused
    }

    var seen: SeenElement {
        SeenElement(id: ElementID(rawValue: id), role: role, name: name, frame: frame, isFocused: isFocused)
    }
}

/// The practice's eyes: a picture of the sample, drawn from the sample's own view.
///
/// Nothing is taken from the screen, so nothing but the sample can be in the picture: not the
/// rest of the setup window, not another app, not the command bar. That is why it may say
/// that FlyHigh's own windows are left out, which `ScreenEyes` says only once the screen
/// stream has left them out.
public struct PracticeEyes: Eyes {
    private let surface: any PracticeSurface

    public init(surface: any PracticeSurface) {
        self.surface = surface
    }

    public var ownWindowsHidden: Bool { true }
    /// The practice never records the screen, so macOS's screen recording question never comes of it.
    public var questionMayBeDue: Bool { false }

    public func open(longEdge: @Sendable (Int, Int, Int) -> Int) async throws(EyesError) {}

    /// The picture is always the sample alone, whatever app the live map names.
    public func follow(_ app: SeenApp?) async throws(EyesError) {}

    /// The sample as it is now. Its view is redrawn in the same main-thread turn as the change
    /// an action made, so there is nothing to wait for. The sample has no password field, so
    /// there is nothing to mask either.
    public func frame(after: Instant?, patience: Duration, masking: [CGRect]) async throws(EyesError) -> SeenFrame {
        let surface = surface
        let captured = Instant.now
        let drawn = await MainActor.run { () -> (data: Data, width: Int, height: Int, rect: CGRect)? in
            guard let rect = surface.screenRect, let image = surface.picture(),
                  let data = NSBitmapImageRep(cgImage: image).representation(
                      using: .jpeg, properties: [.compressionFactor: 0.85]
                  )
            else { return nil }
            return (data, image.width, image.height, rect)
        }
        guard let drawn else { throw EyesError.failed("The practice sample is not on screen.") }
        return SeenFrame(
            data: drawn.data, mediaType: "image/jpeg", pixelWidth: drawn.width, pixelHeight: drawn.height,
            screenRect: drawn.rect, captured: captured, ready: .now
        )
    }

    public func close() async {}
}

/// What is around a practice action. The sample is the app in front and the only app under
/// a point inside it. What macOS shows over everything, the permission prompts and
/// notifications, and the permissions FlyHigh holds, are the real Mac's: `base` answers them.
public struct PracticeSurroundings: Surroundings {
    private let sample: SeenApp
    private let hands: PracticeHands
    private let base: any Surroundings

    public init(hands: PracticeHands, base: any Surroundings) {
        sample = hands.sample
        self.hands = hands
        self.base = base
    }

    public func frontApp() -> SeenApp? { sample }

    /// The sample inside its own area, as the hands last read it; nothing outside it, where the
    /// practice never acts.
    public func app(at point: CGPoint) -> SeenApp? {
        hands.sampleRect?.contains(point) == true ? sample : nil
    }

    public func part(of app: SeenApp) -> String? { nil }
    public func isRunning(_ app: SeenApp) -> Bool { app == sample || base.isRunning(app) }
    public func prompts() -> PromptsShowing { base.prompts() }
    public func promptWords() -> String? { base.promptWords() }
    public func whenPromptsClear() async throws { try await base.whenPromptsClear() }
    public func notification(at point: CGPoint?) -> NotificationLanding { base.notification(at: point) }
    public func hotkeyChord(named name: String) -> [String]? { base.hotkeyChord(named: name) }
    /// The practice opens nothing.
    public func appOpening(_ target: String) async -> SeenApp? { nil }
    public func missingPermissions() -> [Permission] { base.missingPermissions() }
}
