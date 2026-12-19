import Foundation

// Availability slice.
//
// Reine Verschiebung aus `MeasurementDTO.swift`: die Datei lief über
// das 1000-Zeilen-Budget, dieser Block ist der thematisch eigenständigste.
// Kein Verhaltens- oder Signatur-Unterschied.

/// Decoder for the slim summaries slice `GET /api/analytics?slice=summaries`
/// (server `computeSummariesSlice`, `src/lib/analytics/summaries-slice.ts`).
/// The slice carries a per-`MeasurementType` `DataSummary` map whose `count`
/// is the **all-time** observation count — the per-kind has-data signal the
/// web tab-strip gates its pills on (`metric-availability.ts:hasMetricData`).
///
/// **One row for every reader of the slice.** Availability, the metric page's
/// 30-day average and the Insights recovery family all read this one value
/// under `.measurementAvailability`, so opening Insights asks for the slice
/// once (#204): the SWR single flight joins concurrent readers and the
/// fresh row serves the later ones. Each reader takes its own projection.
///
/// We decode only what those readers need — `count`, `latest`, `mean`,
/// `avg30` and `recoveryEmpty`; the slice also carries `bmi` / windowed
/// averages / slope tuples / `lastSeenByType`. Keys are the server
/// `MeasurementType` strings (`WEIGHT`, `BLOOD_PRESSURE_SYS`,
/// `ACTIVITY_STEPS`, …); `MetricKind.availabilitySummaryKey` maps a kind onto
/// its key.
///
/// **Not AI-gated:** the analytics route is deterministic metric math behind a
/// plain `requireAuth`, so the availability path never trips the AI-consent
/// gate the `InsightsStore` comprehensive load carries.
public struct MeasurementAvailabilityDTO: Codable, Sendable {
    public let summaries: [String: CountSummary]
    /// Why the recovery page has nothing to chart (server v1.43.7), `nil` when
    /// there is something to chart. A server older than v1.43.7 sends no field
    /// at all; that reads as ``unreportedReason``.
    public let recoveryEmpty: String?

    /// The account's HRV measure as the server resolved it (`hrvMeasure`,
    /// announced for server 1.51.0 in #233): `HRV_RMSSD`,
    /// `HEART_RATE_VARIABILITY`, or `null` without any HRV reading. Only
    /// meaningful while ``reportsHRVMeasure`` is `true`; an older server sends
    /// no field and the app applies the same rule itself (``HRVMeasureRule``).
    public let hrvMeasure: MetricKind?
    /// `true` when the slice carried `hrvMeasure` with a value this build
    /// reads (`null` included). A missing field or an unknown name is `false`.
    public let reportsHRVMeasure: Bool

    /// The recovery reason assumed when the server does not report one.
    public static let unreportedReason = "general"

    public init(
        summaries: [String: CountSummary],
        recoveryEmpty: String? = nil,
        hrvMeasure: MetricKind? = nil,
        reportsHRVMeasure: Bool = false
    ) {
        self.summaries = summaries
        self.recoveryEmpty = recoveryEmpty
        self.hrvMeasure = hrvMeasure
        self.reportsHRVMeasure = reportsHRVMeasure
    }

    private enum CodingKeys: String, CodingKey {
        case summaries, recoveryEmpty, hrvMeasure
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summaries = try container.decode([String: CountSummary].self, forKey: .summaries)
        // `null` is the server saying "something to chart"; a value this build
        // cannot read is treated the same way rather than failing the slice.
        if container.contains(.recoveryEmpty) {
            recoveryEmpty = try? container.decodeIfPresent(String.self, forKey: .recoveryEmpty)
        } else {
            recoveryEmpty = Self.unreportedReason
        }
        // Optional by design: absent on every server before 1.51.0, and a name
        // this build does not know falls back to the local rule.
        if container.contains(.hrvMeasure) {
            if try container.decodeNil(forKey: .hrvMeasure) {
                hrvMeasure = nil
                reportsHRVMeasure = true
            } else if let wire = try? container.decode(String.self, forKey: .hrvMeasure),
                      let kind = HRVMeasureRule.kind(forWire: wire)
            {
                hrvMeasure = kind
                reportsHRVMeasure = true
            } else {
                hrvMeasure = nil
                reportsHRVMeasure = false
            }
        } else {
            hrvMeasure = nil
            reportsHRVMeasure = false
        }
    }

    /// Always writes `recoveryEmpty`, `null` included, so a cached row reads
    /// back exactly as the server sent it and is never mistaken for an older
    /// server's missing field.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(summaries, forKey: .summaries)
        try container.encode(recoveryEmpty, forKey: .recoveryEmpty)
        // Written only when the server sent it, so a cached row keeps telling
        // a resolved `null` from an older server's missing field.
        if reportsHRVMeasure {
            try container.encode(hrvMeasure?.availabilitySummaryKey, forKey: .hrvMeasure)
        }
    }

    /// One per-kind summary: `count` for availability, the server's `avg30`
    /// (mean of the last 30 days, `null` without a reading in that window) for
    /// the metric page's "30 Tage Durchschnitt" card, and `latest` / `mean`
    /// for the recovery family. The slice's many other fields are ignored.
    /// `Codable` so the SWR coordinator can round-trip it through the on-disk
    /// cache.
    public struct CountSummary: Codable, Sendable {
        public let count: Int?
        public let avg30: Double?
        public let latest: Double?
        public let mean: Double?

        public init(count: Int?, latest: Double? = nil, mean: Double? = nil, avg30: Double? = nil) {
            self.count = count
            self.avg30 = avg30
            self.latest = latest
            self.mean = mean
        }
    }

    /// The same request every reader of the slice sends.
    static var request: APIRequest<MeasurementAvailabilityDTO> {
        .get("/api/analytics", query: [("slice", "summaries")])
    }
}
