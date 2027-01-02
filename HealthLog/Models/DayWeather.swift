import Foundation

/// The `weather` block of `GET /api/day/{date}` (server 1.51, schema
/// `DayWeather`, HealthLog#2146, #246): the weather stored for the day,
/// in the account's units, with the notable-day flags the server decided.
///
/// Absent when no environment row is stored for the day, for a delegate,
/// with the `environment` module off and on older servers. The app shows
/// the values as sent, leaves out a `null` and never recomputes a flag.
public struct DayWeather: Decodable, Sendable, Equatable {
    public struct Flags: Sendable, Equatable {
        public let hotNight: Bool
        public let veryPoorAir: Bool
        /// Pollen kinds at or above their high mark, in the server's order.
        public let highPollen: [String]

        public init(hotNight: Bool = false, veryPoorAir: Bool = false, highPollen: [String] = []) {
            self.hotNight = hotNight
            self.veryPoorAir = veryPoorAir
            self.highPollen = highPollen
        }
    }

    /// `celsius` or `fahrenheit`.
    public let temperatureUnit: String
    public let low: Double?
    public let high: Double?
    /// `mm` or `in`.
    public let precipitationUnit: String
    public let precipitation: Double?
    public let pressureSwingHpa: Double?
    public let flags: Flags

    public init(
        temperatureUnit: String = "celsius",
        low: Double? = nil,
        high: Double? = nil,
        precipitationUnit: String = "mm",
        precipitation: Double? = nil,
        pressureSwingHpa: Double? = nil,
        flags: Flags = Flags()
    ) {
        self.temperatureUnit = temperatureUnit
        self.low = low
        self.high = high
        self.precipitationUnit = precipitationUnit
        self.precipitation = precipitation
        self.pressureSwingHpa = pressureSwingHpa
        self.flags = flags
    }

    /// Whether the section has anything to show.
    public var hasContent: Bool {
        low != nil || high != nil || precipitation != nil || pressureSwingHpa != nil
            || flags.hotNight || flags.veryPoorAir || !flags.highPollen.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case temperature, precipitation, pressureSwingHpa, flags
    }

    private enum TemperatureKeys: String, CodingKey {
        case unit, min, max
    }

    private enum PrecipitationKeys: String, CodingKey {
        case unit, total
    }

    private enum FlagKeys: String, CodingKey {
        case hotNight, veryPoorAir, highPollen
    }

    /// Lenient: a part that is missing or malformed is left out, never the
    /// whole block. A value without its unit is not shown.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let t = try? c.nestedContainer(keyedBy: TemperatureKeys.self, forKey: .temperature)
        let tUnit = t.flatMap { Self.value(String.self, $0, .unit) }
        temperatureUnit = tUnit ?? "celsius"
        low = tUnit == nil ? nil : t.flatMap { Self.value(Double.self, $0, .min) }
        high = tUnit == nil ? nil : t.flatMap { Self.value(Double.self, $0, .max) }
        let p = try? c.nestedContainer(keyedBy: PrecipitationKeys.self, forKey: .precipitation)
        let pUnit = p.flatMap { Self.value(String.self, $0, .unit) }
        precipitationUnit = pUnit ?? "mm"
        precipitation = pUnit == nil ? nil : p.flatMap { Self.value(Double.self, $0, .total) }
        pressureSwingHpa = Self.value(Double.self, c, .pressureSwingHpa)
        let f = try? c.nestedContainer(keyedBy: FlagKeys.self, forKey: .flags)
        flags = Flags(
            hotNight: f.flatMap { Self.value(Bool.self, $0, .hotNight) } ?? false,
            veryPoorAir: f.flatMap { Self.value(Bool.self, $0, .veryPoorAir) } ?? false,
            highPollen: f.flatMap { Self.value([String].self, $0, .highPollen) } ?? []
        )
    }

    /// One field, `nil` when it is missing, `null` or of another type.
    private static func value<T: Decodable, K: CodingKey>(
        _: T.Type,
        _ container: KeyedDecodingContainer<K>,
        _ key: K
    ) -> T? {
        guard let decoded = try? container.decodeIfPresent(T.self, forKey: key) else { return nil }
        return decoded
    }
}

/// One read of `GET /api/day/{date}`: the movement block and the weather.
public struct DayRead: Sendable, Equatable {
    public let movement: DayMovement?
    public let weather: DayWeather?

    public init(movement: DayMovement?, weather: DayWeather? = nil) {
        self.movement = movement
        self.weather = weather
    }
}
