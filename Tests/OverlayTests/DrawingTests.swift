import Foundation
import Testing
@testable import Overlay

private struct Frame: DrawingFrame {
    let pixelWidth = 100, pixelHeight = 80
    let pointsPerPixel = CGSize(width: 2, height: 2)
    func screenPoint(x: Int, y: Int) -> CGPoint { CGPoint(x: x * 2 - 199, y: y * 2 + 1) }
}

/// A frame the model reads on 0 to 1000 across and down, shown on a 1280 by 720 point screen.
private struct NormalizedFrame: DrawingFrame {
    let pixelWidth = 1000, pixelHeight = 1000
    let pointsPerPixel = CGSize(width: 1.28, height: 0.72)
    func screenPoint(x: Int, y: Int) -> CGPoint { CGPoint(x: Double(x) * 1.28, y: Double(y) * 0.72) }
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

    /// Gemini Live 1 wrote a circle's radius and a line's width on the scale across the frame
    /// (FLY-47): a size of 70 is 70 thousandths of the frame's width, on any shape of frame.
    @Test func aSizeOnANormalisedScaleIsReadAcrossTheFrame() throws {
        let parser = DrawingParser(frame: NormalizedFrame())
        guard case .draw(.circle(_, let centre, let radius, let paint)) = try parser.parse("circle 500,500,70 red width 5")
        else { Issue.record(); return }
        #expect(centre == CGPoint(x: 640, y: 360))
        #expect(abs(radius - 89.6) < 1e-9)
        #expect(abs(paint.width - 6.4) < 1e-9)
        guard case .draw(.line(_, _, _, let line)) = try parser.parse("line 200,640,700,640 width 83")
        else { Issue.record(); return }
        #expect(abs(line.width - 106.24) < 1e-9)
    }
}
