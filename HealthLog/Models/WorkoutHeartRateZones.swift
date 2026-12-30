import Foundation

/// #372: the heart rate zones Apple Health stored with a workout (iOS 27):
/// how long it stayed in each one, where the zones begin and end, and who set
/// those limits. Three to nine zones, as the person, the system or the
/// recording app chose them.
///
/// Not `metadata.zoneDurations`: the server reads that place as WHOOP's.
///
/// The server has no field for them yet. ``capability``, the keys below and the
/// field that carries them (``WorkoutIngestDTO/heartRateZones``) are the app's
/// proposal; until a server lists the capability nothing is sent.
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
        /// no upper one.
        public let lowBpm: Int?
        public let highBpm: Int?
        public let seconds: Int

        public init(zone: Int, lowBpm: Int?, highBpm: Int?, seconds: Int) {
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

    private static func bpm(_ value: Double?) -> Int? {
        value.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
    }

    /// What goes to the server with the workout.
    func sendable(defaults: UserDefaults = .standard) -> WorkoutHeartRateZones? {
        guard KnownServerVersion.hasCapability(Self.capability, defaults: defaults),
              Self.sentCounts.contains(zones.count) else { return nil }
        return self
    }
}
