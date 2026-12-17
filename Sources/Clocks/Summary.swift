/// Order statistics of a set of measurements, in the unit of the samples.
public struct Summary: Sendable, Equatable, Codable {
    public let count: Int
    public let min: Double
    public let p50: Double
    public let p95: Double
    public let max: Double
    public let mean: Double

    /// `nil` when there are no samples.
    public init?(of samples: [Double]) {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        count = sorted.count
        min = sorted[0]
        max = sorted[sorted.count - 1]
        p50 = Self.percentile(50, ofSorted: sorted)
        p95 = Self.percentile(95, ofSorted: sorted)
        mean = sorted.reduce(0, +) / Double(sorted.count)
    }

    /// Nearest-rank percentile: the smallest sample with at least `percent` % of samples at or
    /// below it. Always one of the samples, never an interpolated value.
    static func percentile(_ percent: Int, ofSorted sorted: [Double]) -> Double {
        let rank = (percent * sorted.count + 99) / 100
        return sorted[Swift.max(rank, 1) - 1]
    }
}
