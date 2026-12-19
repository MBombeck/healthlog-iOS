import Foundation

/// The Insights **Recovery** family as the page reads it, built by
/// `RecoveryInsightsRepository` from `GET /api/analytics?slice=summaries` and
/// built on every read from the shared slice row (SWR, `.measurementAvailability`).
///
/// **Server-authoritative, never recomputed.** Every number here is a field of
/// the server's per-type summary, passed through unchanged: `latest` is the
/// newest canonical reading, `average30` the server's `avg30`. The app derives
/// nothing from them except which ones to show.
///
/// **Only what is current.** An item exists only when its type has a
/// reading in the last 30 days (`avg30 != nil`), so a value from 2024 never
/// stands on the page as if it were today's. An empty family is still a value:
/// it carries the server's reason the page is empty (`recoveryEmpty`) and the
/// HRV measures with readings, both of which matter without any recovery item.
public struct RecoveryInsightsDTO: Codable, Sendable, Equatable {
    /// The family types with a reading in the last 30 days, in page order.
    public let items: [Item]
    /// Server `recoveryEmpty` (v1.43.7): `general`, `oura_permission`,
    /// `oura_no_resilience`, or `nil` when the server has something to chart.
    /// Rendered as sent; the app never works the reason out itself.
    public let emptyReason: String?
    /// The HRV measures the account has any reading of, all time, in the
    /// order of ``HRVMeasureRule``. The HRV page reads its measure from them
    /// (``hrvMeasure(blocked:)``): RMSSD whenever there is any, SDNN only
    /// without.
    public let hrvMeasuresWithReadings: [MetricKind]

    /// The server's own decision (`hrvMeasure`, server 1.51.0), already
    /// resolved with the modules. Only read while ``serverReportsHRVMeasure``.
    public let serverHRVMeasure: MetricKind?
    /// `true` when the slice carried the server's decision.
    public let serverReportsHRVMeasure: Bool

    public init(
        items: [Item] = [],
        emptyReason: String? = nil,
        hrvMeasuresWithReadings: [MetricKind] = [],
        serverHRVMeasure: MetricKind? = nil,
        serverReportsHRVMeasure: Bool = false
    ) {
        self.items = items
        self.emptyReason = emptyReason
        self.hrvMeasuresWithReadings = hrvMeasuresWithReadings
        self.serverHRVMeasure = serverHRVMeasure
        self.serverReportsHRVMeasure = serverReportsHRVMeasure
    }

    /// The account's HRV measure, `nil` without any HRV reading: the
    /// server's decision when it sent one, else ``HRVMeasureRule`` over the
    /// measures with readings. `blocked` holds the measures a switched-off
    /// module hides; the server's decision already accounts for them.
    public func hrvMeasure(blocked: Set<MetricKind> = []) -> MetricKind? {
        if serverReportsHRVMeasure { return serverHRVMeasure }
        return HRVMeasureRule.primary(hasReadings: { hrvMeasuresWithReadings.contains($0) }, blocked: blocked)
    }

    private enum CodingKeys: String, CodingKey {
        case items, emptyReason, hrvMeasuresWithReadings, serverHRVMeasure, serverReportsHRVMeasure
        /// Before #2013 the value carried only the old decision ("SDNN has
        /// stopped, RMSSD has not"). Read once so such a value never puts the
        /// wrong measure on the page; never written.
        case hrvShowsRMSSD
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([Item].self, forKey: .items) ?? []
        emptyReason = try container.decodeIfPresent(String.self, forKey: .emptyReason)
        if let measures = try? container.decodeIfPresent([String].self, forKey: .hrvMeasuresWithReadings) {
            // An unknown name is skipped, not a failed decode.
            hrvMeasuresWithReadings = measures.compactMap(MetricKind.init(rawValue:))
        } else if (try? container.decodeIfPresent(Bool.self, forKey: .hrvShowsRMSSD)) == true {
            // The old value only knew that RMSSD had readings and SDNN stopped.
            hrvMeasuresWithReadings = [.hrvRMSSD]
        } else {
            // Nothing known: the page stands on SDNN, as it did before.
            hrvMeasuresWithReadings = []
        }
        serverReportsHRVMeasure = (try? container.decodeIfPresent(Bool.self, forKey: .serverReportsHRVMeasure)) == true
        serverHRVMeasure = (try? container.decodeIfPresent(String.self, forKey: .serverHRVMeasure))
            .flatMap { $0.flatMap(MetricKind.init(rawValue:)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encodeIfPresent(emptyReason, forKey: .emptyReason)
        try container.encode(hrvMeasuresWithReadings.map(\.rawValue), forKey: .hrvMeasuresWithReadings)
        try container.encodeIfPresent(serverHRVMeasure?.rawValue, forKey: .serverHRVMeasure)
        try container.encode(serverReportsHRVMeasure, forKey: .serverReportsHRVMeasure)
    }

    /// `true` when at least one family type has a current reading.
    public var hasContent: Bool {
        !items.isEmpty
    }

    /// The item for a server `MeasurementType`, if it is current.
    public func item(for type: String) -> Item? {
        items.first { $0.id == type }
    }

    /// One current family type: its newest reading and its 30-day average,
    /// both exactly as the server summarised them.
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        /// Server `MeasurementType` (e.g. `DAY_STRAIN`).
        public let id: String
        /// Server `latest`, in the type's wire unit.
        public let latest: Double
        /// Server `avg30`, in the type's wire unit.
        public let average30: Double

        public init(id: String, latest: Double, average30: Double) {
            self.id = id
            self.latest = latest
            self.average30 = average30
        }
    }
}
