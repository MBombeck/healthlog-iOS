import Foundation

// MARK: - What the watch widgets can be set to (#366)

/// One reading for the watch widgets, with its last days as a short line.
public struct WatchReading: Codable, Sendable, Equatable, Identifiable {
    public struct Point: Codable, Sendable, Equatable {
        public let at: Date
        public let value: Double

        public init(at: Date, value: Double) {
            self.at = at
            self.value = value
        }
    }

    public let latest: WatchSnapshot.LatestMeasurement
    /// One point per day, oldest first. In the unit the server stores.
    public internal(set) var trend: [Point]

    public var id: String {
        latest.kindRaw
    }

    public init(latest: WatchSnapshot.LatestMeasurement, trend: [Point]) {
        self.latest = latest
        self.trend = trend
    }
}

/// One score ring as the Home screen of the phone shows it. Number, fill and
/// band are the server's.
public struct WatchRing: Codable, Sendable, Equatable, Identifiable {
    /// The server's ring id (`HEALTH_SCORE`, `SLEEP_SCORE`, ...).
    public let id: String
    public let name: String
    public let shortName: String
    /// What stands in the ring: the number, "2/3", or the dash.
    public let valueText: String
    public let fraction: Double
    /// `green` / `yellow` / `red`, `nil` for a neutral ring.
    public let band: String?
    /// The day the ring is about (`YYYY-MM-DD`, account zone).
    public let day: String?
    /// The server says the score rests on an earlier day.
    public let isStale: Bool

    public init(
        id: String, name: String, shortName: String, valueText: String,
        fraction: Double, band: String?, day: String?, isStale: Bool
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.valueText = valueText
        self.fraction = fraction
        self.band = band
        self.day = day
        self.isStale = isStale
    }
}

/// A medication the wearer can pick for a widget.
public struct WatchMedicationName: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// **#366 — what the snapshot carries on top.** One optional key on the
/// wire, and every field in it optional: an older phone sends none, an older
/// watch reads past it, and a field this build cannot read costs only itself.
public struct WatchSnapshotExtras: Codable, Sendable, Equatable {
    /// The doses of the next account day, so the morning's dose is known
    /// after midnight without the phone.
    public var upcomingDoses: [WatchSnapshot.Dose]?
    public var readings: [WatchReading]?
    /// In the order of the phone's Home screen.
    public var rings: [WatchRing]?
    public var medications: [WatchMedicationName]?
    /// The module keys the account switched off. A key that is absent is on.
    public var disabledModules: [String]?
    /// The account's clock (`AUTO`, `H12`, `H24`).
    public var timeFormat: String?

    public init(
        upcomingDoses: [WatchSnapshot.Dose]? = nil,
        readings: [WatchReading]? = nil,
        rings: [WatchRing]? = nil,
        medications: [WatchMedicationName]? = nil,
        disabledModules: [String]? = nil,
        timeFormat: String? = nil
    ) {
        self.upcomingDoses = upcomingDoses
        self.readings = readings
        self.rings = rings
        self.medications = medications
        self.disabledModules = disabledModules
        self.timeFormat = timeFormat
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        upcomingDoses = (try? c.decodeIfPresent([WatchSnapshot.Dose].self, forKey: .upcomingDoses)).flatMap(\.self)
        readings = (try? c.decodeIfPresent([WatchReading].self, forKey: .readings)).flatMap(\.self)
        rings = (try? c.decodeIfPresent([WatchRing].self, forKey: .rings)).flatMap(\.self)
        medications = (try? c.decodeIfPresent([WatchMedicationName].self, forKey: .medications)).flatMap(\.self)
        disabledModules = (try? c.decodeIfPresent([String].self, forKey: .disabledModules)).flatMap(\.self)
        timeFormat = (try? c.decodeIfPresent(String.self, forKey: .timeFormat)).flatMap(\.self)
    }

    private enum CodingKeys: String, CodingKey {
        case upcomingDoses, readings, rings, medications, disabledModules, timeFormat
    }
}

public extension WatchSnapshot {
    /// Whether the account has `module` switched on (F16). On when the phone
    /// did not say.
    func isModuleOn(_ module: String) -> Bool {
        extras?.disabledModules?.contains(module) != true
    }
}

// MARK: - Readings: which ones travel

public extension WatchReading {
    /// The kinds the widgets list first.
    static let preferredKinds = ["bloodPressure", "weight", "glucose", "pulse"]
    static let maxReadings = 12
    static let maxPoints = 10

    /// The preferred kinds in their order, then the newest, capped.
    static func selected(from readings: [WatchReading]) -> [WatchReading] {
        let preferred = preferredKinds.compactMap { kind in readings.first { $0.id == kind } }
        let others = readings
            .filter { !preferredKinds.contains($0.id) }
            .sorted { $0.latest.recordedAt > $1.latest.recordedAt }
        return (preferred + others).prefix(maxReadings).map {
            WatchReading(latest: $0.latest, trend: Array($0.trend.suffix(maxPoints)))
        }
    }
}

// MARK: - Size

public extension WatchSnapshot {
    /// The most a snapshot may weigh on the wire. It travels on every change
    /// and is read by every widget of the face.
    static let maxWireBytes = 32 * 1024

    var wireBytes: Int {
        WatchTransport.encode(snapshot: self)[WatchTransport.snapshotKey]?.count ?? 0
    }

    /// This snapshot within `limit`: the extras go in order of use, trends
    /// first. Today's doses are never cut.
    func fitted(to limit: Int = maxWireBytes) -> WatchSnapshot {
        let cuts: [(inout WatchSnapshotExtras) -> Void] = [
            { $0.readings = $0.readings?.enumerated().map { $0 < 4 ? $1 : WatchReading(latest: $1.latest, trend: []) } },
            { $0.readings = $0.readings?.map { WatchReading(latest: $0.latest, trend: []) } },
            { $0.readings = $0.readings.map { Array($0.prefix(4)) } },
            { $0.medications = nil },
            { $0.upcomingDoses = $0.upcomingDoses.map { Array($0.prefix(8)) } },
            { $0.readings = nil },
            { $0.rings = nil },
            { $0.upcomingDoses = nil }
        ]
        var fitted = self
        for cut in cuts {
            guard fitted.wireBytes > limit, var extras = fitted.extras else { break }
            cut(&extras)
            fitted.extras = extras
        }
        return fitted
    }
}
