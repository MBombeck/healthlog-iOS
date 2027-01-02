import Foundation

/// Wire-form mirror of `GET /api/insights/intraday?kind=spo2|hrv&date=YYYY-MM-DD`
/// (server 1.51.0, schema `IntradayVitalResponse`, #215), behind the
/// feature key `insights.vital-intraday`.
///
/// One local day of SpO2 or HRV readings in ten-minute buckets (hourly for a
/// day older than the server's raw window). Same timezone and gap doctrine as
/// ``IntradayPulseDTO``: `startMinute` is wall-clock minutes since local
/// midnight in ``timezone``, and an absent bucket is a gap the chart never
/// bridges. There is no baseline and no tension window.
///
/// ``type`` names the one series the server picked for the day
/// (`OXYGEN_SATURATION`, `HEART_RATE_VARIABILITY` for SDNN, `HRV_RMSSD`),
/// ``source`` the one source. Both are `nil` and ``series`` empty on a day
/// without readings, and on an HRV day whose readings belong to the recovery
/// module while that module is off (the server answers 200, never 403).
public struct IntradayVitalDTO: Decodable, Sendable, Equatable {
    /// The two series the route serves; the raw value is the `kind` query.
    public enum Kind: String, Sendable, CaseIterable {
        case spo2
        case hrv

        /// The metric page that shows this day curve.
        public var metric: MetricKind {
            switch self {
            case .spo2: .spo2
            case .hrv: .hrv
            }
        }

        /// The kind a metric page asks for, or `nil` for every other page.
        public init?(metric: MetricKind) {
            switch metric {
            case .spo2: self = .spo2
            case .hrv: self = .hrv
            default: return nil
            }
        }
    }

    public let dateKey: String
    public let timezone: String
    public let kind: String
    /// `OXYGEN_SATURATION`, `HEART_RATE_VARIABILITY` (SDNN) or `HRV_RMSSD`;
    /// `nil` on a day without readings.
    public let type: String?
    /// The one source drawn for the day, as the server ranked it.
    public let source: String?
    public let unit: String?
    public let bucketMinutes: Int
    public let resolution: String
    public let series: [IntradayPulseDTO.Bucket]

    public init(
        dateKey: String,
        timezone: String,
        kind: String,
        type: String?,
        source: String?,
        unit: String?,
        bucketMinutes: Int,
        resolution: String,
        series: [IntradayPulseDTO.Bucket]
    ) {
        self.dateKey = dateKey
        self.timezone = timezone
        self.kind = kind
        self.type = type
        self.source = source
        self.unit = unit
        self.bucketMinutes = bucketMinutes
        self.resolution = resolution
        self.series = series
    }

    private enum CodingKeys: String, CodingKey {
        case dateKey, timezone, kind, type, source, unit, bucketMinutes, resolution, series
    }

    /// Tolerant like the pulse payload: a missing optional field or an
    /// unexpected literal never costs the whole day.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dateKey = try c.decode(String.self, forKey: .dateKey)
        timezone = (try? c.decodeIfPresent(String.self, forKey: .timezone)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        unit = try? c.decodeIfPresent(String.self, forKey: .unit)
        bucketMinutes = (try? c.decodeIfPresent(Int.self, forKey: .bucketMinutes)) ?? 10
        resolution = (try? c.decodeIfPresent(String.self, forKey: .resolution)) ?? IntradayPulseDTO.Resolution.tenMin.rawValue
        series = (try? c.decodeIfPresent([IntradayPulseDTO.Bucket].self, forKey: .series)) ?? []
    }

    /// The HRV statistic of the day, from ``type``; `nil` for SpO2 and for a
    /// type this build does not know.
    public enum HRVStatistic: Sendable, Equatable {
        case sdnn
        case rmssd
    }

    public var hrvStatistic: HRVStatistic? {
        switch type {
        case "HEART_RATE_VARIABILITY": .sdnn
        case "HRV_RMSSD": .rmssd
        default: nil
        }
    }

    /// The web shows its "not enough readings" state below three buckets.
    public static let minimumBuckets = 3

    /// `true` when the day has enough buckets to draw a curve.
    public var hasCurve: Bool {
        series.count >= Self.minimumBuckets
    }

    /// The day in the pulse chart's shape: no baseline, no tension window.
    /// The chart and the navigator math are the pulse day curve's own.
    public var chartDay: IntradayPulseDTO {
        IntradayPulseDTO(
            dateKey: dateKey,
            timezone: timezone,
            bucketMinutes: bucketMinutes,
            series: series,
            baseline: nil,
            baselineSource: IntradayPulseDTO.BaselineSource.none.rawValue,
            tension: nil,
            resolution: resolution
        )
    }
}
