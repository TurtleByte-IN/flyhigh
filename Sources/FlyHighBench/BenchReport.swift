import Clocks
import Foundation

struct ActionRecord: Codable {
    let command: String
    let postToAckMs: Double
}

struct RunRecord: Codable {
    let run: Int
    /// Keyed by `Span` name. The click span is the mean of the run's clicks; each click is in `actions`.
    let ms: [String: Double]
    let actions: [ActionRecord]
}

struct BenchReport: Codable {
    struct Host: Codable {
        let machine: String
        let system: String
        let framePixelWidth: Int
        let framePixelHeight: Int
    }

    var schema = 1
    let startedAt: Date
    let host: Host
    let options: BenchOptions
    /// Keyed by `Span` name, over every sample of the measured runs.
    let summary: [String: Summary]
    let runs: [RunRecord]

    init(startedAt: Date, host: Host, options: BenchOptions, runs: [RunRecord]) {
        self.startedAt = startedAt
        self.host = host
        self.options = options
        self.runs = runs
        var summary: [String: Summary] = [:]
        for span in Span.allCases {
            let samples: [Double] = switch span {
            case .clickToAck: runs.flatMap(\.actions).filter { $0.command == "click" }.map(\.postToAckMs)
            default: runs.compactMap { $0.ms[span.rawValue] }
            }
            summary[span.rawValue] = Summary(of: samples)
        }
        self.summary = summary
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url)
    }

    static let columns = Span.allCases

    static var tableHeader: String {
        "run".padding(toLength: 5, withPad: " ", startingAt: 0)
            + columns.map { cell($0.rawValue, for: $0) }.joined(separator: " ")
    }

    static func tableRow(_ run: RunRecord) -> String {
        row(String(run.run)) { run.ms[$0.rawValue] }
    }

    var summaryRows: [String] {
        let rows: [(String, KeyPath<Summary, Double>)] = [("p50", \.p50), ("p95", \.p95), ("min", \.min), ("max", \.max)]
        return rows.map { name, statistic in
            Self.row(name) { summary[$0.rawValue]?[keyPath: statistic] }
        }
    }

    private static func row(_ name: String, value: (Span) -> Double?) -> String {
        name.padding(toLength: 5, withPad: " ", startingAt: 0)
            + columns.map { span in cell(value(span).map { String(format: "%.3f", $0) } ?? "-", for: span) }
                .joined(separator: " ")
    }

    private static func cell(_ text: String, for span: Span) -> String {
        String(repeating: " ", count: max(span.rawValue.count - text.count, 0)) + text
    }
}

extension BenchReport.Host {
    static func current(framePixelWidth: Int, framePixelHeight: Int) -> Self {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return Self(
            machine: String(decoding: model.prefix { $0 != 0 }, as: UTF8.self),
            system: ProcessInfo.processInfo.operatingSystemVersionString,
            framePixelWidth: framePixelWidth,
            framePixelHeight: framePixelHeight
        )
    }
}
