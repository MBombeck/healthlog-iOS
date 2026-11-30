import Foundation

/// **The pregnancy / postpartum state, as far as the forecast is concerned
/// (server v1.49, `CyclePregnancyDTO` in `src/lib/cycle/dto.ts`).**
///
/// Rides `GET /api/cycle/calendar` and `GET /api/cycle/profile` as `pregnancy`.
/// While `predictionsPaused` is true the server sends `prediction: null` on
/// purpose (`forecastActive` in `engine-adapter.ts`), and the app must not
/// stand its own forecast in for it (Bughunt 3, H4). `state` is kept raw so a
/// later value decodes; the app reads only the pause.
public struct CyclePregnancyDTO: Codable, Sendable, Equatable, Hashable {
    /// `PREGNANT`, `POSTPARTUM` or `nil`, resolved on the owner's day.
    public let state: String?
    public let predictionsPaused: Bool

    public init(state: String?, predictionsPaused: Bool) {
        self.state = state
        self.predictionsPaused = predictionsPaused
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try? c.decodeIfPresent(String.self, forKey: .state)
        predictionsPaused = (try? c.decodeIfPresent(Bool.self, forKey: .predictionsPaused)) ?? false
    }
}

/// **H4 — does the server withhold the forecast on purpose?**
///
/// The server answers `prediction: null` exactly when the forecast is off:
/// prediction switched off, raw-chart mode, or a pregnancy / postpartum
/// state pausing it (`forecastActive`). The on-device engine stands in only
/// when the server could not be asked or is older; it never overrides one of
/// these three choices. Reads the calendar's slim profile first (what the
/// last envelope said), then the full profile.
public enum CycleForecastPolicy {
    public static func isWithheld(calendar: CycleCalendarResponse?, profile: CycleProfileDTO?) -> Bool {
        if let slim = calendar?.profile, !slim.predictionEnabled || slim.rawChartMode { return true }
        if calendar?.pregnancy?.predictionsPaused == true { return true }
        if let profile, !profile.predictionEnabled || profile.rawChartMode { return true }
        return profile?.pregnancy?.predictionsPaused == true
    }
}
