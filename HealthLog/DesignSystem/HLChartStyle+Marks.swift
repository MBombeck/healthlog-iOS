import Charts

// MARK: - How a line runs between two points

// Apart from the tokens in `Tokens+Charts.swift`: those are compiled into the
// widgets as well, which draw no Swift Chart of their own.

extension HLChartStyle {
    /// The one curve of a series: smooth, and between two neighbours never
    /// above or below them, so it shows no peak that was not measured.
    static let seriesInterpolation: InterpolationMethod = .monotone

    /// Straight from reading to reading, only where the chart also marks each
    /// reading of a spot measurement (blood pressure, glucose). The reference
    /// page draws these; no other chart takes it.
    static let measuredInterpolation: InterpolationMethod = .linear
}
