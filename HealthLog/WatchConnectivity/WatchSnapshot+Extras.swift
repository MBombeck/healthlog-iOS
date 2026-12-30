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

/// What the phone calls a metric. The wrist has no list of all metrics.
public struct WatchValueKind: Codable, Sendable, Equatable, Identifiable {
    /// The `MetricKind` raw value.
    public let id: String
    public let title: String
    public let symbol: String

    public init(id: String, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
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
    /// #370 — the Home score row draws this ring. `nil` from an older
    /// phone build.
    public let isOnHome: Bool?
    /// #370 — the day the phone read the ring on (`YYYY-MM-DD`, account
    /// zone). ``day`` can lie before it for a score that is about today: a
    /// readiness rests on the nights before. `nil` from an older phone build.
    public let readDay: String?

    public init(
        id: String, name: String, shortName: String, valueText: String,
        fraction: Double, band: String?, day: String?, isStale: Bool, isOnHome: Bool? = nil, readDay: String? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.valueText = valueText
        self.fraction = fraction
        self.band = band
        self.day = day
        self.isStale = isStale
        self.isOnHome = isOnHome
        self.readDay = readDay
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

/// A dose of an earlier day the phone knows as taken or skipped.
public struct WatchSettledDose: Codable, Sendable, Equatable {
    public let dose: WatchDoseRef
    public let isTaken: Bool

    public init(dose: WatchDoseRef, isTaken: Bool) {
        self.dose = dose
        self.isTaken = isTaken
    }
}

extension WatchDoseRef {
    func isSameSlot(as other: WatchDoseRef) -> Bool {
        medicationID == other.medicationID && abs(slot.timeIntervalSince(other.slot)) < 60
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
    /// #369 — the metrics the person defined, and the mood
    /// (``WidgetValueChoice``). A mood carries its level, 1 to 5, as the value.
    public var personal: [WatchReading]?
    /// #369 — the names of the metrics that have no reading: one of them
    /// can still be picked in a widget from before.
    public var kindsWithoutReading: [WatchValueKind]?
    /// In the order of the phone's Home screen.
    public var rings: [WatchRing]?
    public var medications: [WatchMedicationName]?
    /// The module keys the account switched off. A key that is absent is on.
    public var disabledModules: [String]?
    /// The account's clock (`AUTO`, `H12`, `H24`).
    public var timeFormat: String?
    /// "Hide medication name" or "Hide content in notifications" is on: the
    /// face shows a neutral label. The Watch app itself goes on naming them.
    public var hidesMedicationNames: Bool?
    /// #386 — doses of the last days that are in the record by now. Only
    /// with them a tap of an earlier day that was "not saved" ends on the
    /// wrist: today's list does not name its dose any more.
    public var settledBefore: [WatchSettledDose]?

    public init(
        upcomingDoses: [WatchSnapshot.Dose]? = nil,
        readings: [WatchReading]? = nil,
        personal: [WatchReading]? = nil,
        kindsWithoutReading: [WatchValueKind]? = nil,
        rings: [WatchRing]? = nil,
        medications: [WatchMedicationName]? = nil,
        disabledModules: [String]? = nil,
        timeFormat: String? = nil,
        hidesMedicationNames: Bool? = nil,
        settledBefore: [WatchSettledDose]? = nil
    ) {
        self.upcomingDoses = upcomingDoses
        self.readings = readings
        self.personal = personal
        self.kindsWithoutReading = kindsWithoutReading
        self.rings = rings
        self.medications = medications
        self.disabledModules = disabledModules
        self.timeFormat = timeFormat
        self.hidesMedicationNames = hidesMedicationNames
        self.settledBefore = settledBefore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        upcomingDoses = (try? c.decodeIfPresent([WatchSnapshot.Dose].self, forKey: .upcomingDoses)).flatMap(\.self)
        readings = (try? c.decodeIfPresent([WatchReading].self, forKey: .readings)).flatMap(\.self)
        personal = (try? c.decodeIfPresent([WatchReading].self, forKey: .personal)).flatMap(\.self)
        kindsWithoutReading = (try? c.decodeIfPresent([WatchValueKind].self, forKey: .kindsWithoutReading)).flatMap(\.self)
        rings = (try? c.decodeIfPresent([WatchRing].self, forKey: .rings)).flatMap(\.self)
        medications = (try? c.decodeIfPresent([WatchMedicationName].self, forKey: .medications)).flatMap(\.self)
        disabledModules = (try? c.decodeIfPresent([String].self, forKey: .disabledModules)).flatMap(\.self)
        timeFormat = (try? c.decodeIfPresent(String.self, forKey: .timeFormat)).flatMap(\.self)
        hidesMedicationNames = (try? c.decodeIfPresent(Bool.self, forKey: .hidesMedicationNames)).flatMap(\.self)
        settledBefore = (try? c.decodeIfPresent([WatchSettledDose].self, forKey: .settledBefore)).flatMap(\.self)
    }

    private enum CodingKeys: String, CodingKey {
        case upcomingDoses, readings, personal, kindsWithoutReading, rings, medications, disabledModules, timeFormat
        case hidesMedicationNames, settledBefore
    }
}

public extension WatchSnapshot {
    /// Whether the account has `module` switched on (F16). On when the phone
    /// did not say.
    func isModuleOn(_ module: String) -> Bool {
        extras?.disabledModules?.contains(module) != true
    }

    /// Whether the face may not name a medication. Names stand when the phone
    /// did not say.
    var hidesMedicationNames: Bool {
        extras?.hidesMedicationNames == true
    }
}

// MARK: - Readings: which ones travel

public extension WatchReading {
    /// The kinds the widgets list first.
    static let preferredKinds = ["bloodPressure", "weight", "glucose", "pulse"]
    /// As many as the phone widget offers. With fewer, a metric picked on the
    /// wrist but measured rarely was pushed out by newer kinds, and the face
    /// then said it had no value (#369).
    static let maxReadings = 40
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
        func plain(_ readings: [WatchReading]?, from first: Int) -> [WatchReading]? {
            readings?.enumerated().map { $0 < first ? $1 : WatchReading(latest: $1.latest, trend: []) }
        }
        let cuts: [(inout WatchSnapshotExtras) -> Void] = [
            { $0.readings = plain($0.readings, from: 12) },
            { $0.personal = plain($0.personal, from: 4) },
            { $0.readings = plain($0.readings, from: 4) },
            { $0.readings = plain($0.readings, from: 0) },
            { $0.personal = plain($0.personal, from: 0) },
            { $0.kindsWithoutReading = nil },
            { $0.readings = $0.readings.map { Array($0.prefix(12)) } },
            { $0.readings = $0.readings.map { Array($0.prefix(4)) } },
            { $0.medications = nil },
            { $0.upcomingDoses = $0.upcomingDoses.map { Array($0.prefix(8)) } },
            { $0.readings = nil },
            { $0.personal = nil },
            { $0.rings = nil },
            { $0.settledBefore = nil },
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
