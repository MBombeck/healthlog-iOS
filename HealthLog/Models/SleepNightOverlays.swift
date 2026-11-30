import Foundation

/// **Server 1.50 B (#197)**: `overlays` on `GET /api/sleep/night`, the
/// night metrics the timeline can draw as lines (`SleepNightOverlays` in the
/// OpenAPI document).
///
/// Resolved and bucketed by the server: one source per metric, every line on
/// one grid starting at `from`. The app draws what it gets and never re-picks
/// a source or recomputes a value. `null` when there is no main night and when
/// the main night is `reconstructed` (stage totals have no timeline), and
/// absent from a server before 1.50; all three show nothing.
public struct SleepNightOverlays: Codable, Sendable, Equatable {
    /// Grid origin: the session start less 15 minutes.
    public let from: Date
    /// Grid end: the session end plus 15 minutes.
    public let to: Date
    public let bucketMinutes: Int
    public let metrics: [SleepNightOverlayMetric]

    public init(from: Date, to: Date, bucketMinutes: Int, metrics: [SleepNightOverlayMetric]) {
        self.from = from
        self.to = to
        self.bucketMinutes = bucketMinutes
        self.metrics = metrics
    }

    private enum CodingKeys: String, CodingKey { case from, to, bucketMinutes, metrics }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.decode(Date.self, forKey: .from)
        to = try c.decode(Date.self, forKey: .to)
        bucketMinutes = try c.decode(Int.self, forKey: .bucketMinutes)
        // One metric this build cannot read (a newer kind) drops alone.
        let rows = try c.decodeIfPresent([LossyMetric].self, forKey: .metrics) ?? []
        metrics = rows.compactMap(\.metric)
    }

    private struct LossyMetric: Decodable {
        let metric: SleepNightOverlayMetric?
        init(from decoder: Decoder) {
            metric = try? SleepNightOverlayMetric(from: decoder)
        }
    }

    /// Metrics with a series: the switches under the timeline.
    public var lines: [SleepNightOverlayMetric] {
        metrics.filter { !$0.points.isEmpty }
    }

    /// Metrics with one value for the night: a number under the chart, never
    /// a line.
    public var nightValues: [SleepNightOverlayMetric] {
        metrics.filter { $0.points.isEmpty && $0.nightValue != nil }
    }
}

/// The closed set of night metrics (`NightOverlayKind` on the server).
public enum SleepNightOverlayKind: String, Codable, Sendable, CaseIterable, Hashable {
    case pulse
    case hrv
    case respiration
    case spo2
    case skinTemperature
    case roomTemperature
}

/// One metric of the night.
public struct SleepNightOverlayMetric: Codable, Sendable, Equatable, Identifiable {
    public var id: SleepNightOverlayKind {
        kind
    }

    public let kind: SleepNightOverlayKind
    /// The `MeasurementType` drawn (HRV: SDNN or RMSSD; skin: an absolute
    /// wrist reading or a deviation from baseline).
    public let type: String
    /// Canonical unit token of `type`.
    public let unit: String
    public let source: String
    /// Ascending, one point per bucket holding a reading; a missing bucket is
    /// a gap, not a zero.
    public let points: [Point]
    /// The night's one value when there is no series.
    public let nightValue: Double?
    /// Over the readings inside the session; `nil` without a series.
    public let summary: Summary?

    public struct Point: Codable, Sendable, Equatable {
        /// Bucket start on the shared grid.
        public let at: Date
        /// Mean of the bucket's readings.
        public let value: Double
        public let min: Double
        public let max: Double

        public init(at: Date, value: Double, min: Double, max: Double) {
            self.at = at
            self.value = value
            self.min = min
            self.max = max
        }
    }

    public struct Summary: Codable, Sendable, Equatable {
        public let min: Double
        public let max: Double
        public let avg: Double

        public init(min: Double, max: Double, avg: Double) {
            self.min = min
            self.max = max
            self.avg = avg
        }
    }

    public init(
        kind: SleepNightOverlayKind,
        type: String,
        unit: String,
        source: String,
        points: [Point],
        nightValue: Double?,
        summary: Summary?
    ) {
        self.kind = kind
        self.type = type
        self.unit = unit
        self.source = source
        self.points = points
        self.nightValue = nightValue
        self.summary = summary
    }

    private enum CodingKeys: String, CodingKey { case kind, type, unit, source, points, nightValue, summary }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(SleepNightOverlayKind.self, forKey: .kind)
        type = try c.decode(String.self, forKey: .type)
        unit = (try? c.decodeIfPresent(String.self, forKey: .unit)) ?? ""
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
        let raw = (try? c.decodeIfPresent([LossyPoint].self, forKey: .points)) ?? []
        points = raw.compactMap(\.point).filter(\.value.isFinite)
        nightValue = (try? c.decodeIfPresent(Double.self, forKey: .nightValue)).flatMap { $0?.isFinite == true ? $0 : nil }
        summary = try? c.decodeIfPresent(Summary.self, forKey: .summary)
    }

    private struct LossyPoint: Decodable {
        let point: Point?
        init(from decoder: Decoder) {
            point = try? Point(from: decoder)
        }
    }
}

// MARK: - Choosing lines (pure)

/// Which lines the timeline draws: at most two, the choice remembered on the
/// device. Mirrors the web's `nextOverlaySelection`: turning a shown line off
/// removes it, turning one on appends it and drops the one chosen first past
/// the limit; a chosen kind this night does not hold stays chosen for the
/// nights that do.
public enum SleepNightOverlaySelection {
    public static let maximumLines = 2
    public static let defaultsKey = "hl.sleep.night.overlayLines"

    /// The stored choice, cleaned: unknown kinds and repeats dropped, at most
    /// two kept (the most recent last).
    public static func decode(_ stored: String?) -> [SleepNightOverlayKind] {
        guard let stored, !stored.isEmpty else { return [] }
        var out: [SleepNightOverlayKind] = []
        for raw in stored.split(separator: ",") {
            if let kind = SleepNightOverlayKind(rawValue: String(raw)), !out.contains(kind) { out.append(kind) }
        }
        return Array(out.suffix(maximumLines))
    }

    public static func encode(_ kinds: [SleepNightOverlayKind]) -> String {
        kinds.map(\.rawValue).joined(separator: ",")
    }

    /// The chosen kinds this night can draw, in the order chosen.
    public static func shown(
        chosen: [SleepNightOverlayKind],
        overlays: SleepNightOverlays?
    ) -> [SleepNightOverlayKind] {
        let drawable = Set(overlays?.lines.map(\.kind) ?? [])
        return chosen.filter { drawable.contains($0) }
    }

    public static func toggled(
        _ kind: SleepNightOverlayKind,
        chosen: [SleepNightOverlayKind],
        shown: [SleepNightOverlayKind]
    ) -> [SleepNightOverlayKind] {
        if shown.contains(kind) { return chosen.filter { $0 != kind } }
        return Array((chosen.filter { $0 != kind } + [kind]).suffix(maximumLines))
    }
}

// MARK: - Drawing lines (pure)

/// One line ready for the chart: its runs between real gaps, each point placed
/// on the line's own scale, and that scale's range.
public struct SleepNightOverlayLine: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public let at: Date
        /// As sent (canonical unit).
        public let value: Double
    }

    public let kind: SleepNightOverlayKind
    /// Runs of samples to draw as one stroke each; a line breaks between runs.
    public let runs: [[Sample]]
    /// The value range the line's own scale spans (with a margin), canonical.
    public let domain: ClosedRange<Double>
}

/// The web's `buildOverlayRows` (`src/lib/sleep/overlay-lines.ts`) for one
/// line: a gap of up to three times the line's usual spacing (at least three
/// buckets) is bridged with the straight line between its two readings, a
/// longer one breaks the line; the line is cut to the session, with a point
/// on each edge when it runs across it. Drawing aid only: every value the app
/// prints is a reading or the server's summary.
public enum SleepNightOverlayGeometry {
    public static func line(
        _ metric: SleepNightOverlayMetric,
        gridFrom: Date,
        bucketMinutes: Int,
        sessionStart: Date,
        sessionEnd: Date
    ) -> SleepNightOverlayLine? {
        let bucket = Double(max(1, bucketMinutes) * 60)
        var readings: [Int: Double] = [:]
        for point in metric.points where point.value.isFinite {
            readings[Int((point.at.timeIntervalSince(gridFrom) / bucket).rounded())] = point.value
        }
        let indices = readings.keys.sorted()
        guard let lo = readings.values.min(), let hi = readings.values.max() else { return nil }
        var drawn = readings
        if indices.count >= 2 {
            let steps = zip(indices.dropFirst(), indices).map { $0 - $1 }
            let maxGap = max(3.0, 3 * median(steps.map(Double.init)))
            for (a, b) in zip(indices, indices.dropFirst()) where b - a > 1 && Double(b - a) <= maxGap {
                guard let va = readings[a], let vb = readings[b] else { continue }
                for k in (a + 1) ..< b {
                    drawn[k] = va + (vb - va) * Double(k - a) / Double(b - a)
                }
            }
        }
        let runs = cut(drawn, gridFrom: gridFrom, bucket: bucket, start: sessionStart, end: sessionEnd)
        guard !runs.isEmpty else { return nil }
        let pad = Swift.max((hi - lo) * 0.15, abs(hi) * 0.02, 0.5)
        return SleepNightOverlayLine(kind: metric.kind, runs: runs, domain: (lo - pad) ... (hi + pad))
    }

    /// `value` on a line's scale placed into `0 ... height` (the chart's lane
    /// span), so two lines with different units share one plot.
    public static func position(_ value: Double, in domain: ClosedRange<Double>, height: Double) -> Double {
        let span = domain.upperBound - domain.lowerBound
        guard span > 0 else { return height / 2 }
        return (value - domain.lowerBound) / span * height
    }

    private static func cut(
        _ drawn: [Int: Double],
        gridFrom: Date,
        bucket: Double,
        start: Date,
        end: Date
    ) -> [[SleepNightOverlayLine.Sample]] {
        let first = Int((start.timeIntervalSince(gridFrom) / bucket).rounded(.up))
        let last = Int((end.timeIntervalSince(gridFrom) / bucket).rounded(.down))
        var runs: [[SleepNightOverlayLine.Sample]] = []
        var run: [SleepNightOverlayLine.Sample] = []
        /// An edge between two buckets: the straight line between them, when
        /// the line runs through both.
        func edge(_ t: Date) -> SleepNightOverlayLine.Sample? {
            let pos = t.timeIntervalSince(gridFrom) / bucket
            let floorIdx = Int(pos.rounded(.down))
            let ceilIdx = Int(pos.rounded(.up))
            guard let a = drawn[floorIdx], let b = drawn[ceilIdx] else { return nil }
            return .init(at: t, value: a + (b - a) * (pos - Double(floorIdx)))
        }
        if let lead = edge(start), gridFrom.addingTimeInterval(Double(first) * bucket) != start {
            run.append(lead)
        }
        if first <= last {
            for idx in Swift.max(0, first) ... Swift.max(0, last) {
                if let value = drawn[idx] {
                    run.append(.init(at: gridFrom.addingTimeInterval(Double(idx) * bucket), value: value))
                } else if !run.isEmpty {
                    runs.append(run)
                    run = []
                }
            }
        }
        if !run.isEmpty, let tail = edge(end), let lastAt = run.last?.at, lastAt < end {
            run.append(tail)
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}
