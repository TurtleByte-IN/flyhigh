import Clocks
import Commands
import CoreGraphics
import Testing

@testable import Hands

private func scanned(
    _ key: String, _ role: String = "button", _ name: String? = nil,
    frame: CGRect = CGRect(x: 10, y: 10, width: 80, height: 20), secure: Bool = false, disabled: Bool = false,
    focused: Bool = false, layer: MapLayer = .focusedWindow
) -> ScannedElement<String> {
    ScannedElement(
        key: key, role: role, name: name ?? key, frame: frame, isSecure: secure, isDisabled: disabled,
        isFocused: focused, layer: layer
    )
}

private func at(_ milliseconds: UInt64) -> Instant {
    Instant(nanoseconds: milliseconds * 1_000_000)
}

@Suite struct MapStoreTests {
    @Test func anElementKeepsItsIdForAsLongAsWalksFindIt() {
        var store = MapStore<String>()
        store.replaceAll([scanned("ok"), scanned("cancel")], at: at(1))
        let ok = store.snapshot().elements.first { $0.name == "ok" }!.id

        store.replaceAll([scanned("cancel"), scanned("help"), scanned("ok")], at: at(2))
        let after = store.snapshot()
        #expect(after.elements.first { $0.name == "ok" }?.id == ok)
        #expect(Set(after.elements.map(\.id)).count == 3)
        #expect(store.key(for: ok) == "ok")
    }

    @Test func anIdIsNeverGivenToAnotherElement() {
        var store = MapStore<String>()
        store.replaceAll([scanned("ok")], at: at(1))
        let first = store.snapshot().elements[0].id
        store.replaceAll([], at: at(2))
        #expect(store.key(for: first) == nil)
        store.replaceAll([scanned("ok")], at: at(3))
        #expect(store.snapshot().elements[0].id != first)

        // A store for the next app carries on where this one stopped.
        var next = MapStore<String>(firstID: store.upcomingID)
        next.replaceAll([scanned("other")], at: at(4))
        #expect(next.snapshot().elements[0].id.rawValue > store.snapshot().elements[0].id.rawValue)
    }

    @Test func aChangeIsDatedAndFocusMovingIsNotAChange() {
        var store = MapStore<String>()
        store.replaceAll([scanned("ok"), scanned("field", "field")], at: at(1))
        let version = store.version

        store.replaceAll([scanned("ok"), scanned("field", "field")], at: at(2))
        #expect(store.version == version, "an identical walk changes nothing")

        store.replaceAll([scanned("ok"), scanned("field", "field", focused: true)], at: at(3))
        #expect(store.version > version)
        #expect(store.element(for: "field")?.isFocused == true)
        #expect(store.element(for: "field")?.changedAt == at(1))

        store.replaceAll([scanned("ok", disabled: true), scanned("field", "field", focused: true)], at: at(4))
        #expect(store.element(for: "ok")?.changedAt == at(4))
        #expect(store.element(for: "field")?.changedAt == at(1))
    }

    @Test func oneElementCanBeUpdatedRemovedOrFocusedWithoutAWalk() {
        var store = MapStore<String>()
        store.replaceAll([scanned("ok"), scanned("field", "field", focused: true)], at: at(1))

        let known = store.update(scanned("ok", "button", "Save"), at: at(2))
        #expect(known)
        #expect(store.element(for: "ok")?.name == "Save")
        let unknown = store.update(scanned("stranger"), at: at(2))
        #expect(!unknown)

        store.setFocused("ok")
        #expect(store.snapshot().elements.filter(\.isFocused).map(\.name) == ["Save"])
        store.setFocused(nil)
        #expect(store.snapshot().elements.filter(\.isFocused).isEmpty)

        store.remove("ok", at: at(3))
        #expect(store.snapshot().elements.map(\.name) == ["field"])
    }

    @Test func aPointKnowsWhenWhatIsThereLastChanged() {
        var store = MapStore<String>()
        let left = CGRect(x: 0, y: 0, width: 50, height: 20)
        let right = CGRect(x: 100, y: 0, width: 50, height: 20)
        store.replaceAll([scanned("a", frame: left), scanned("b", frame: right)], at: at(1))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 10, y: 10)) == at(1))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 500, y: 500)) == nil)

        // "a" goes away: its place has changed, "b" has not.
        store.replaceAll([scanned("b", frame: right)], at: at(5))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 10, y: 10)) == at(5))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 110, y: 10)) == at(1))

        // "b" moves: both where it was and where it is have changed.
        store.replaceAll([scanned("b", frame: left.offsetBy(dx: 0, dy: 200))], at: at(9))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 110, y: 10)) == at(9))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 10, y: 210)) == at(9))
    }

    @Test func aNewlyMappedAppMakesEveryPointChanged() {
        var store = MapStore<String>(since: at(7))
        store.replaceAll([scanned("a")], at: at(8))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 900, y: 900)) == at(7))
    }

    @Test func forgetsOldDisappearances() {
        var store = MapStore<String>()
        store.replaceAll([scanned("a")], at: at(1))
        store.replaceAll([], at: at(2))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 20, y: 20)) == at(2))
        store.replaceAll([], at: at(2 + UInt64(MapStore<String>.removalMemoryMilliseconds) + 1))
        #expect(store.snapshot().lastChange(at: CGPoint(x: 20, y: 20)) == nil)
    }
}

@Suite struct MapSnapshotTests {
    private let mapping = FrameMapping(
        pixelWidth: 2000, pixelHeight: 1000, displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 500),
        capturedAt: at(0)
    )

    private func snapshot() -> MapSnapshot {
        var store = MapStore<String>()
        store.replaceAll([
            scanned("Other", frame: CGRect(x: 600, y: 300, width: 50, height: 20), layer: .otherWindow),
            scanned("Second", frame: CGRect(x: 200, y: 100, width: 60, height: 20)),
            scanned("First", frame: CGRect(x: 100, y: 101, width: 60, height: 20), disabled: true),
            scanned("Password", "field", frame: CGRect(x: 100, y: 200, width: 120, height: 22), secure: true, focused: true),
            scanned("File", "menu", frame: CGRect(x: 40, y: 0, width: 30, height: 24), layer: .menuBar),
            scanned("Paste", "menuitem", frame: CGRect(x: 50, y: 30, width: 100, height: 22), layer: .menu),
            scanned("Off screen", frame: CGRect(x: 1200, y: 100, width: 60, height: 20)),
        ], at: at(1))
        return store.snapshot()
    }

    @Test func writesTheAgreedLinesMostUsefulFirstInFramePixels() {
        let lines = snapshot().lines(in: mapping).map { line in
            // Ids depend on the order of the walk; the rest is what the model reads.
            line.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
        }
        #expect(lines == [
            #"menuitem "Paste" 100,60,200,44"#,
            #"button "First" 200,202,120,40 disabled"#,
            #"button "Second" 400,200,120,40"#,
            #"field "Password" 200,400,240,44 secure focused"#,
            #"menu "File" 80,0,60,48"#,
            #"button "Other" 1200,600,100,40"#,
        ])
        #expect(snapshot().lines(in: mapping).allSatisfy { $0.hasPrefix("#") })
    }

    @Test func capsTheLines() {
        #expect(snapshot().lines(in: mapping, limit: 2).count == 2)
    }

    @Test func aNameStaysOnOneLineInsideItsQuotes() {
        #expect(MapSnapshot.quoted("Say \"hi\"\nnow") == "Say 'hi' now")
        #expect(MapSnapshot.quoted(String(repeating: "x", count: 200)).count == MapSnapshot.longestName + 1)
    }

    @Test func suppliesTheRectanglesOfPasswordFields() {
        #expect(snapshot().secureFrames == [CGRect(x: 100, y: 200, width: 120, height: 22)])
    }

    @Test func findsTheSmallestElementInTheTopmostLayerAtAPoint() {
        var store = MapStore<String>()
        store.replaceAll([
            scanned("row", "row", frame: CGRect(x: 0, y: 0, width: 400, height: 40)),
            scanned("inner", frame: CGRect(x: 10, y: 10, width: 40, height: 20)),
            scanned("item", "menuitem", frame: CGRect(x: 0, y: 0, width: 300, height: 300), layer: .menu),
        ], at: at(1))
        let snapshot = store.snapshot()
        #expect(snapshot.element(at: CGPoint(x: 20, y: 20))?.name == "item")
        #expect(snapshot.element(at: CGPoint(x: 350, y: 20))?.name == "row")
        #expect(snapshot.element(at: CGPoint(x: 900, y: 900)) == nil)
    }
}

@Suite struct FrameMappingTests {
    private let mapping = FrameMapping(
        pixelWidth: 3024, pixelHeight: 1964, displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        capturedAt: at(0)
    )

    @Test func aPixelMapsToThePointAtItsMiddle() {
        #expect(mapping.point(forPixel: (0, 0)) == CGPoint(x: 0.25, y: 0.25))
        #expect(mapping.point(forPixel: (3023, 1963)) == CGPoint(x: 1511.75, y: 981.75))
    }

    @Test func aFrameOfAScreenThatIsNotAtTheOriginIsOffset() {
        let second = FrameMapping(
            pixelWidth: 1000, pixelHeight: 500, displayFrame: CGRect(x: 1512, y: -200, width: 2000, height: 1000),
            capturedAt: at(0)
        )
        #expect(second.point(forPixel: (500, 250)) == CGPoint(x: 2513, y: 301))
    }

    @Test func knowsWhatIsInsideThePicture() {
        #expect(mapping.contains(pixel: (0, 0)))
        #expect(mapping.contains(pixel: (3023, 1963)))
        #expect(!mapping.contains(pixel: (3024, 10)))
        #expect(!mapping.contains(pixel: (10, -1)))
    }

    @Test func aRectangleIsCutToThePicture() throws {
        let rect = try #require(mapping.pixelRect(for: CGRect(x: 1500, y: 10, width: 100, height: 20)))
        #expect(rect.x == 3000 && rect.y == 20 && rect.width == 24 && rect.height == 40)
        #expect(mapping.pixelRect(for: CGRect(x: 2000, y: 10, width: 100, height: 20)) == nil)
    }
}
