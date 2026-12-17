import CoreGraphics
import Foundation
import Testing

@testable import Capture

@Suite struct FrameGeometryTests {
    /// A 5K display at 2 pixels a point, to the right of and below the main display's origin,
    /// pictured 1568 pixels wide.
    private let geometry = FrameGeometry(
        displayID: 7,
        pixelWidth: 1568,
        pixelHeight: 882,
        screenRect: CGRect(x: 2560, y: -200, width: 2560, height: 1440),
        displayScale: 2
    )

    @Test func aPixelMapsToTheScreenPointAtItsCentre() {
        let first = geometry.screenPoint(x: 0, y: 0)
        #expect(abs(first.x - (2560 + 0.5 * 2560 / 1568)) < 1e-9)
        #expect(abs(first.y - (-200 + 0.5 * 1440 / 882)) < 1e-9)
        let last = geometry.screenPoint(x: 1567, y: 881)
        #expect(last.x < 2560 + 2560 && last.x > 2560 + 2560 - 2)
        #expect(last.y < 1240 && last.y > 1238)
    }

    @Test func everyPixelSurvivesTheRoundTripThroughScreenPoints() {
        for (x, y) in [(0, 0), (1, 1), (783, 440), (1567, 881), (1000, 3)] {
            let pixel = geometry.pixel(atScreenPoint: geometry.screenPoint(x: x, y: y))
            #expect(pixel?.x == x && pixel?.y == y)
        }
    }

    @Test func aPointOffTheDisplayIsInNoPixel() {
        #expect(geometry.pixel(atScreenPoint: CGPoint(x: 100, y: 100)) == nil)
        #expect(geometry.pixel(atScreenPoint: CGPoint(x: 2560 + 2560, y: 0)) == nil)
    }

    @Test func aScreenRectangleCoversEveryPixelItTouches() {
        // 10 points are 6.125 pixels here: the rectangle touches pixels 6 to 12 across.
        let pixels = geometry.pixelRect(coveringScreenRect: CGRect(x: 2570, y: -190, width: 10, height: 10))
        #expect(pixels == PixelRect(x: 6, y: 6, width: 7, height: 7))
        let back = geometry.screenRect(of: pixels!)
        #expect(back.contains(CGRect(x: 2570, y: -190, width: 10, height: 10)))
    }

    @Test func aRectangleIsCutToTheFrameAndGoneWhenOutside() {
        let half = geometry.pixelRect(coveringScreenRect: CGRect(x: 2500, y: -300, width: 100, height: 200))
        #expect(half?.x == 0 && half?.y == 0)
        #expect(geometry.pixelRect(coveringScreenRect: CGRect(x: 0, y: 0, width: 100, height: 100)) == nil)
        #expect(geometry.pixelRect(coveringScreenRect: CGRect(x: 2600, y: 0, width: 0, height: 10)) == nil)
    }

    @Test func thePictureFitsTheLongEdgeAndIsEven() {
        #expect(FrameGeometry.fittedSize(nativeWidth: 5120, nativeHeight: 2880, longEdge: 1568) == (1568, 882))
        #expect(FrameGeometry.fittedSize(nativeWidth: 2880, nativeHeight: 5120, longEdge: 1568) == (882, 1568))
        #expect(FrameGeometry.fittedSize(nativeWidth: 3024, nativeHeight: 1964, longEdge: 1568) == (1568, 1018))
    }

    @Test func thePictureIsNeverLargerThanTheDisplay() {
        #expect(FrameGeometry.fittedSize(nativeWidth: 1280, nativeHeight: 720, longEdge: 1568) == (1280, 720))
        #expect(FrameGeometry.fittedSize(nativeWidth: 1281, nativeHeight: 721, longEdge: 4000) == (1280, 720))
    }

    @Test func geometryTravelsAsJSON() throws {
        let data = try JSONEncoder().encode(geometry)
        #expect(try JSONDecoder().decode(FrameGeometry.self, from: data) == geometry)
    }
}

@Suite struct PixelRectTests {
    @Test func unionHoldsBoth() {
        let union = PixelRect(x: 10, y: 10, width: 5, height: 5).union(PixelRect(x: 0, y: 12, width: 4, height: 20))
        #expect(union == PixelRect(x: 0, y: 10, width: 15, height: 22))
    }

    @Test func fractionsGrowOutwardsToWholePixels() {
        let rect = PixelRect(covering: CGRect(x: 311.15, y: 849.54, width: 946.31, height: 23.89), frameWidth: 1568, frameHeight: 882)
        #expect(rect == PixelRect(x: 311, y: 849, width: 947, height: 25))
    }
}

@Suite struct DirtyRectTests {
    private let geometry = FrameGeometry(
        displayID: 1, pixelWidth: 1568, pixelHeight: 882,
        screenRect: CGRect(x: 0, y: 0, width: 2560, height: 1440), displayScale: 2
    )

    @Test func readsTheDictionariesScreenCaptureKitSends() {
        let sent: [Any] = [
            CGRect(x: 0, y: 831.16, width: 1568, height: 18.375).dictionaryRepresentation,
            CGRect(x: 0, y: 0, width: 0, height: 0).dictionaryRepresentation,
        ]
        #expect(ScreenStream.dirtyRects(sent, in: geometry) == [PixelRect(x: 0, y: 831, width: 1568, height: 19)])
    }

    @Test func readsTheValuesTheHeaderPromises() {
        let sent: [Any] = [NSValue(rect: CGRect(x: 4, y: 6, width: 10, height: 10))]
        #expect(ScreenStream.dirtyRects(sent, in: geometry) == [PixelRect(x: 4, y: 6, width: 10, height: 10)])
    }

    @Test func noListIsNoChange() {
        #expect(ScreenStream.dirtyRects(nil, in: geometry).isEmpty)
    }
}
