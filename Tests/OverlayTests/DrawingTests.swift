import Foundation
import Testing
@testable import Overlay

private struct Frame: DrawingFrame {
    let pixelWidth = 100, pixelHeight = 80
    let pointsPerPixel = CGSize(width: 2, height: 2)
    func screenPoint(x: Int, y: Int) -> CGPoint { CGPoint(x: x * 2 - 199, y: y * 2 + 1) }
}

@Suite struct DrawingTests {
    let parser = DrawingParser(frame: Frame(), elements: ["42": (3, 4)])

    @Test func mapsPixelsAndElementIDs() throws {
        let line = try parser.parse("line #42,5,6 red stroke #12345678 width 1.5 id a")
        guard case .draw(.line(let id, let a, let b, let paint)) = line else { Issue.record(); return }
        #expect(id == "a")
        #expect(a == CGPoint(x: -193, y: 9))
        #expect(b == CGPoint(x: -189, y: 13))
        #expect(paint.width == 3)
        #expect(paint.stroke == .rgba(0x12345678))
        #expect(try parser.parse("clear") == .clear)
    }

    @Test func retainsLiteralAndFont() throws {
        let result = try parser.parse("label #42 style title2 font \"Avenir Next\" emphasized id t : Gear:  [[sf:camera]]")
        guard case .draw(.label(_, _, let text, let style)) = result else { Issue.record(); return }
        #expect(text == "Gear:  [[sf:camera]]")
        #expect(style.font == "Avenir Next")
        #expect(style.style == .title2 && style.emphasized)
    }

    @Test(arguments: ["circle 0,0,4 fill blue", "arc #42,3,-90,180", "polyline #42 1,2 #42", "box 0,1,#42 fill #AA0033", "platter 0,0,99,79 tint green radius 0"])
    func distinctUnnamedMarks(_ line: String) throws {
        #expect(try parser.parse(line) != parser.parse(line))
    }

    @Test(arguments: ["line 1,1,1,1", "line 1,1,100,10", "arc 0,0,2,nan,5", "circle 1,1,-1", "circle 1,1,1 #12", "box 9,9,0,0", "polyline 1,1 1,1", "label #5 : hi", "label 1,1 style title2 size 1 : hi", "label 1,1 : ", "label 1,1 font bad : test", "platter 1,1,2,2 radius -1", "clear id a", "line 0,0,1,1 fill red", "circle 1,1,1 width inf", "clear\nclear"])
    func rejectsInvalid(_ line: String) {
        #expect(throws: DrawingError.self) { try parser.parse(line) }
    }
}
