import AppKit

/// The app's icon as the system hands it to Finder, at each size, written out and compared
/// with the icon of an app that has none of its own.
@MainActor
enum Icons {
    struct Size: Encodable {
        let points: Int
        let file: String
        /// False when the system drew its generic app icon: the bundle's own icon did not load.
        let differsFromGeneric: Bool
        /// Of the pixels that are not transparent: the share that is near white (the feather)
        /// and the share in which blue is the strongest colour (the indigo tile).
        let whiteShare: Double
        let blueShare: Double
    }

    struct Output: Encodable {
        let app: String
        let sizes: [Size]
    }

    static func run(_ list: [String]) throws {
        let arguments = try Arguments(list, flags: [])
        guard let app = arguments.value("--app"), let out = arguments.value("--out") else {
            throw DriveError("icons needs --app and --out")
        }
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let own = NSWorkspace.shared.icon(forFile: app)
        let generic = NSWorkspace.shared.icon(for: .applicationBundle)
        var sizes: [Size] = []
        for points in [16, 32, 64, 128, 256, 512] {
            let drawn = try bitmap(of: own, points: points)
            let plain = try bitmap(of: generic, points: points)
            let file = "\(out)/icon-\(points).png"
            guard let png = drawn.representation(using: .png, properties: [:]) else { throw DriveError("could not encode a PNG") }
            try png.write(to: URL(fileURLWithPath: file))
            var solid = 0, white = 0, blue = 0
            for y in 0..<drawn.pixelsHigh {
                for x in 0..<drawn.pixelsWide {
                    guard let colour = drawn.colorAt(x: x, y: y), colour.alphaComponent > 0.9 else { continue }
                    solid += 1
                    let (r, g, b) = (colour.redComponent, colour.greenComponent, colour.blueComponent)
                    if r > 0.9, g > 0.9, b > 0.9 {
                        white += 1
                    } else if b > r + 0.1, b > g + 0.1 {
                        blue += 1
                    }
                }
            }
            sizes.append(Size(
                points: points, file: file, differsFromGeneric: drawn.tiffRepresentation != plain.tiffRepresentation,
                whiteShare: Double(white) / Double(max(solid, 1)), blueShare: Double(blue) / Double(max(solid, 1))
            ))
        }
        try printJSON(Output(app: app, sizes: sizes))
    }

    private static func bitmap(of image: NSImage, points: Int) throws -> NSBitmapImageRep {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: points, pixelsHigh: points, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw DriveError("could not make a bitmap") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: points, height: points), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }
}
