import CoreGraphics
import Overlay
import Testing

@Suite struct OverlayInterfaceTests {
    @Test func everyKindOfDrawingAnswersToItsID() {
        let drawings: [Drawing] = [
            .line(id: "a", from: .zero, to: CGPoint(x: 1, y: 1)),
            .circle(id: "b", center: .zero, radius: 4),
            .arc(id: "c", center: .zero, radius: 4, startDegrees: 0, endDegrees: 90),
            .polyline(id: "d", points: [.zero, CGPoint(x: 1, y: 0)]),
            .label(id: "e", at: .zero, text: "Here"),
            .platter(id: "f", frame: CGRect(x: 0, y: 0, width: 10, height: 10)),
        ]
        #expect(drawings.map(\.id.rawValue) == ["a", "b", "c", "d", "e", "f"])
    }

    @MainActor
    private final class Recorder: OverlaySurface {
        var shown: [DrawingID: Drawing] = [:]
        var pointer: CGPoint?
        func show(_ drawing: Drawing) { shown[drawing.id] = drawing }
        func remove(_ id: DrawingID) { shown[id] = nil }
        func removeAll() { shown = [:] }
        func movePointer(to point: CGPoint) { pointer = point }
    }

    @MainActor
    @Test func aSurfaceCanBeDrivenThroughTheInterfaceAlone() {
        let recorder = Recorder()
        let surface: any OverlaySurface = recorder
        surface.show(.label(id: "hint", at: .zero, text: "Click here"))
        surface.show(.label(id: "hint", at: .zero, text: "Now here"))
        surface.movePointer(to: CGPoint(x: 3, y: 4))
        #expect(recorder.shown == ["hint": .label(id: "hint", at: .zero, text: "Now here")])
        surface.remove("hint")
        #expect(recorder.shown.isEmpty)
        #expect(recorder.pointer == CGPoint(x: 3, y: 4))
    }
}
