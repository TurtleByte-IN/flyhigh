import CoreGraphics

/// The three commands the loop bench's script uses, one per line. The command language itself
/// is the `Commands` module, and `flyhigh-bench hands` runs all of it through Hands; this
/// script keeps its own reading of just these three until the loop drives the bench.
enum BenchCommand: Equatable {
    case move(CGPoint)
    /// A click where the pointer was last moved.
    case click
    case text(String)

    struct Unreadable: Error, Equatable {
        let line: String
    }

    init(line: String) throws(Unreadable) {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let argument = parts.count > 1 ? String(parts[1]) : nil
        switch (parts.first, argument) {
        case ("click", nil):
            self = .click
        case ("text", let text?) where !text.isEmpty:
            self = .text(text)
        case ("move", let pair?):
            let numbers = pair.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
            guard numbers.count == 2, let x = numbers[0], let y = numbers[1] else {
                throw Unreadable(line: line)
            }
            self = .move(CGPoint(x: x, y: y))
        default:
            throw Unreadable(line: line)
        }
    }

    var line: String {
        switch self {
        case .move(let point): "move \(Int(point.x.rounded())),\(Int(point.y.rounded()))"
        case .click: "click"
        case .text(let text): "text \(text)"
        }
    }
}
