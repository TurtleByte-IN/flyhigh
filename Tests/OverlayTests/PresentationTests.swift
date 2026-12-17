import AppKit
import Testing
@testable import Overlay

@Suite struct PresentationTests {
    @Test func pauseFreezesInFlightAndClickUsesPostedPosition() {
        var motion = Motion(origin: .zero, target: .zero, began: 0)
        let end = CGPoint(x: 600, y: -300)
        motion.update(.moved(end), at: 0, speed: .balanced, reduced: false)
        let sample = motion.position(at: 0.6)
        #expect(abs(sample.x - 300) < 0.1)
        motion.update(.paused, at: 0.6, speed: .balanced, reduced: false)
        #expect(motion.position(at: 100) == sample)
        motion.update(.pressed(end), at: 101, speed: .balanced, reduced: false)
        #expect(motion.position(at: 101) == end)
        motion.update(.moved(.zero), at: 102, speed: .deliberate, reduced: true)
        #expect(motion.position(at: 102) == .zero)
    }

    @Test func speedPresetsChangeTravelOnly() {
        let positions = [OverlaySettings.Speed.deliberate, .balanced, .fast].map { speed in
            var motion = Motion(origin: .zero, target: .zero, began: 0)
            motion.update(.moved(CGPoint(x: 100, y: 0)), at: 1, speed: speed, reduced: false)
            return motion.position(at: 1.7).x
        }
        #expect(positions[0] < positions[1] && positions[1] < positions[2] && positions[2] == 100)
    }

    @MainActor @Test func strokeAndControlFollowRescaledDisplay() {
        let original = CGRect(x: -800, y: 20, width: 800, height: 600)
        let mark = Mark(.circle(id: "a", center: CGPoint(x: -400, y: 320), radius: 100), display: original)
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        parent.addSubview(mark)
        mark.frame = parent.bounds
        mark.bounds = original
        #expect(mark.containsMark(CGPoint(x: 250, y: 150)))
        #expect(!mark.containsMark(CGPoint(x: 200, y: 150)))
        #expect(mark.containsMark(parent.convert(mark.dismissCenter, from: mark)))
        let moved = CGRect(x: 1200, y: -300, width: 400, height: 300)
        mark.updateVisibility(fields: nil, desktop: moved)
        #expect(mark.isHidden)
        mark.updateVisibility(fields: [CGRect(x: 1449, y: -151, width: 10, height: 20)], desktop: moved)
        #expect(mark.isHidden)
        mark.updateVisibility(fields: [CGRect(x: 1300, y: -151, width: 10, height: 20)], desktop: moved)
        #expect(!mark.isHidden)
    }

    @MainActor @Test func symbolIsEmbeddedWithoutChangingAnswerText() throws {
        let text = "Camera [[sf:camera]]"
        let label = Lettering().attributed(text, answer: false)
        #expect(label.string == "Camera \u{fffc}")
        #expect(label.attribute(.attachment, at: 7, effectiveRange: nil) is NSTextAttachment)
        #expect(Lettering().attributed(text, answer: true).string == text)
    }

    @MainActor @Test func renderedLineHasTransparentSurroundings() throws {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let mark = Mark(.line(id: "test", from: CGPoint(x: 20, y: 50), to: CGPoint(x: 80, y: 50)), display: rect)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            mark.appearance = NSAppearance(named: appearance)
            let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: image))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.clear(rect)
            mark.draw(rect)
            NSGraphicsContext.restoreGraphicsState()
            let ink = try #require(image.colorAt(x: 50, y: 50))
            #expect(ink.alphaComponent > 0.9 && ink.blueComponent > ink.redComponent)
            #expect(image.colorAt(x: 50, y: 10)?.alphaComponent == 0)
        }
    }
}
