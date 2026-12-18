import AppKit
import Hands
import Overlay

/// The real overlay: FlyHigh's pointer, the model's drawings and its short answers over every
/// display, behind the loop's `Showing`. It is fed Hands's pointer events and the live map's
/// password fields directly, so neither waits for the loop.
@MainActor
public final class OverlayShowing: Showing {
    private final class Regions: SecureRegions {
        var passwordFields: [CGRect]?
    }

    private let regions = Regions()
    private var overlay: DesktopOverlay?
    private let hands: RealHands
    private var feeds: [Task<Void, Never>] = []

    /// Whether FlyHigh's pointer is drawn: the feather menu's "Show pointer".
    public var showsPointer = true {
        didSet { if !showsPointer { overlay?.posted(.hidden) } }
    }

    /// Whether the model's drawings and answers are drawn: the feather menu's "On-screen notes".
    public var showsNotes = true {
        didSet { if !showsNotes { overlay?.removeAll() } }
    }

    /// The Mac's own pointer is FlyHigh's (`HandsSettings.takesOverPointer`), so none is drawn.
    public var systemCursor = false {
        didSet { overlay?.systemCursor = systemCursor }
    }

    public init(hands: RealHands) {
        self.hands = hands
    }

    public func open() {
        guard overlay == nil else { return }
        let overlay = DesktopOverlay(regions: regions)
        overlay.systemCursor = systemCursor
        self.overlay = overlay
        let pointer = hands.runner.pointer
        feeds.append(Task { [weak self] in
            for await event in pointer {
                guard let self, self.showsPointer else { continue }
                let posted: PointerEvent = switch event.phase {
                case .moved: .sampledMove(event.location)
                case .pressed: .pressed(event.location)
                case .released: .released(event.location)
                case .dragging: .dragging(event.location)
                }
                self.overlay?.posted(posted)
            }
        })
        // A password field that appears must hide what is drawn over it at once, not at the
        // next turn.
        let updates = hands.liveMap.updates
        feeds.append(Task { [weak self] in
            for await snapshot in updates { self?.secure(snapshot.secureFrames) }
        })
    }

    /// Draws FlyHigh's pointer where another source than Hands says: the practice sample in
    /// setup, whose hands act on the sample and not through Hands. Lasts until `close()`.
    public func follow(_ pointer: AsyncStream<PointerEvent>) {
        feeds.append(Task { [weak self] in
            for await event in pointer {
                guard let self, self.showsPointer else { continue }
                self.overlay?.posted(event)
            }
        })
    }

    public func secure(_ fields: [CGRect]?) {
        guard regions.passwordFields != fields else { return }
        regions.passwordFields = fields
        overlay?.refresh()
    }

    private struct Frame: DrawingFrame {
        let mapping: FrameMapping
        var pixelWidth: Int { mapping.pixelWidth }
        var pixelHeight: Int { mapping.pixelHeight }
        var pointsPerPixel: CGSize { mapping.pointsPerPixel }
        func screenPoint(x: Int, y: Int) -> CGPoint { mapping.point(forPixel: (x, y)) }
    }

    public func draw(line: String, mapping: FrameMapping, elements: [SeenElement]) throws {
        var centres: [String: (Int, Int)] = [:]
        for element in elements {
            guard let box = mapping.pixelRect(for: element.frame) else { continue }
            centres[String(element.id.rawValue)] = (box.x + box.width / 2, box.y + box.height / 2)
        }
        let command: DrawingCommand
        do {
            command = try DrawingParser(frame: Frame(mapping: mapping), elements: centres).parse(line)
        } catch {
            throw DrawingRefusal(Self.words(for: error as? DrawingError))
        }
        guard showsNotes else { return }
        switch command {
        case .draw(let drawing): overlay?.show(drawing)
        case .clear: overlay?.removeAll()
        }
    }

    private static func words(for error: DrawingError?) -> String {
        switch error {
        case .coordinate: "A drawing coordinate is missing or outside the frame."
        case .unknownElement: "The drawing names an element that is not in the live map."
        case .emptyShape: "The drawing has no size."
        case .color: "The drawing's color is not a color name, #RRGGBB or #RRGGBBAA."
        case .option: "The drawing has an option this shape does not take, or one twice."
        case .size: "A drawing size is not a positive number."
        case .style: "The label's style or font cannot be read."
        case .missingText: "The label has no text after the colon."
        case .syntax, nil: "This drawing line cannot be read."
        }
    }

    public func say(_ text: String) {
        guard showsNotes else { return }
        let display = Display.id(containing: InputPoster.pointerLocation)
        if let display { overlay?.say(text, on: display) } else { overlay?.say(text) }
    }

    public func pointer(_ state: PointerState) {
        guard showsPointer || state == .hidden else { return }
        switch state {
        case .waiting: overlay?.posted(.waiting)
        case .paused: overlay?.posted(.paused)
        case .hidden: overlay?.posted(.hidden)
        }
    }

    public func close() {
        feeds.forEach { $0.cancel() }
        feeds = []
        overlay?.close()
        overlay = nil
    }
}

private enum Display {
    /// The display a screen point is on.
    static func id(containing point: CGPoint) -> CGDirectDisplayID? {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return nil }
        return display
    }
}
