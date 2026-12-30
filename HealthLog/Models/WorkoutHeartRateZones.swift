import Foundation

/// #372: the heart rate zones Apple Health stored with a workout (iOS 27):
/// how long it stayed in each one, where the zones begin and end, and who set
/// those limits. Three to nine zones, as the person, the system or the
/// recording app chose them.
///
/// Not `metadata.zoneDurations`: the server reads that place as WHOOP's.
///
/// `heartRateZones` on a workout of `POST /api/workouts/batch` and on `GET
/// /api/workouts/{id}` (server 1.51.0). Until a server lists ``capability``
/// nothing is sent.
public struct WorkoutHeartRateZones: Codable, Sendable, Equatable {
    static let capability = "workout.heart-rate-zones"
    /// Apple's own range. A workout outside it goes out without its zones
    /// instead of failing the batch it is in.
    static let sentCounts = 3 ... 9

    public enum Source: String, Codable, Sendable, Equatable {
        /// Apple worked the limits out.
        case system
        /// The person set them.
        case user
        /// The app that recorded the workout set them.
        case app
    }

    public struct Zone: Codable, Sendable, Equatable {
        /// 1 is the lowest.
        public let zone: Int
        /// Beats per minute; the lowest zone has no lower limit, the highest
        /// no upper one. One decimal, as the server keeps them.
        public let lowBpm: Double?
        public let highBpm: Double?
        public let seconds: Int

        public init(zone: Int, lowBpm: Double?, highBpm: Double?, seconds: Int) {
            self.zone = zone
            self.lowBpm = lowBpm
            self.highBpm = highBpm
            self.seconds = seconds
        }
    }

    public let source: Source
    public let zones: [Zone]

    public init(source: Source, zones: [Zone]) {
        self.source = source
        self.zones = zones
    }

    /// One zone as HealthKit names it.
    struct Reading: Equatable {
        let low: Double?
        let high: Double?
        let seconds: Double
    }

    /// `readings` from the lowest zone up. `nil` when no time was spent in any
    /// of them: then there is nothing to show and nothing to send.
    init?(source: Source, readings: [Reading]) {
        guard readings.contains(where: { $0.seconds > 0 }),
              readings.allSatisfy({ $0.seconds.isFinite && $0.seconds >= 0 }) else { return nil }
        self.source = source
        zones = readings.enumerated().map { index, reading in
            Zone(
                zone: index + 1,
                lowBpm: Self.bpm(reading.low),
                highBpm: Self.bpm(reading.high),
                seconds: Int(reading.seconds.rounded())
            )
        }
    }

    /// A limit of 0 is no limit: HealthKit may write the open end that way.
    private static func bpm(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite && $0 > 0 ? ($0 * 10).rounded() / 10 : nil }
    }

    /// What goes to the server with the workout. Zones it would refuse stay
    /// here, and the workout goes out without them.
    func sendable(defaults: UserDefaults = .standard) -> WorkoutHeartRateZones? {
        guard KnownServerVersion.hasCapability(Self.capability, defaults: defaults), isWellFormed else { return nil }
        return self
    }

    /// The server's rules: three to nine zones, none ending under its beginning
    /// or beginning under the end of the one before. Limits that are the same
    /// once rounded are fine.
    private var isWellFormed: Bool {
        guard Self.sentCounts.contains(zones.count) else { return false }
        var floor = 0.0
        for zone in zones {
            guard (0 ... 604_800).contains(zone.seconds) else { return false }
            if let low = zone.lowBpm {
                guard low >= floor, low <= 300 else { return false }
                floor = low
            }
            if let high = zone.highBpm {
                guard high >= floor, high <= 300 else { return false }
                floor = high
            }
        }
        return true
    }
}

extension WorkoutIngestDTO {
    /// The workout as it may go out now: a kept one can meet a server that
    /// does not take zones.
    func listed(defaults: UserDefaults = .standard) -> WorkoutIngestDTO {
        var workout = self
        workout.heartRateZones = heartRateZones?.sendable(defaults: defaults)
        return workout
    }
}

/// Zones the app cannot read cost the zones, never the workout around them.
/// The decoder of a workout picks this over the standard one.
extension KeyedDecodingContainer {
    func decodeIfPresent(_: WorkoutHeartRateZones.Type, forKey key: Key) throws -> WorkoutHeartRateZones? {
        guard contains(key) else { return nil }
        return try? decode(WorkoutHeartRateZones.self, forKey: key)
    }
}
