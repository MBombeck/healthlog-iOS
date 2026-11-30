import Foundation

/// **Server 1.50 B (#195)**: whether the configured server has treatment
/// series.
///
/// Server 1.50 names no `features` key for them, so the route itself is the
/// answer: `GET /api/treatment-series` answers 200 on a server that has it and
/// 404 on 1.49 and older. Vorsorge reads that list anyway, so the read is the
/// probe and costs nothing extra. Its outcome is remembered for the two places
/// that cannot wait for a read: the series choice on a visit (1.49 refuses an
/// unknown `seriesId` key) and a push that names a series
/// (`/checkups?series=<id>`).
///
/// Unknown (never read on this server) is closed. The remembered answer
/// belongs to one server version: a different version on `/api/version`
/// forgets it, so an upgrade from 1.49 to 1.50 opens the series on the next
/// Vorsorge read, and a server switch forgets it outright.
public enum TreatmentSeriesCapability {
    public static let defaultsKey = "hl.server.treatmentSeries"
    static let versionKey = "hl.server.treatmentSeries.version"

    /// What one read of the list said about the route.
    public enum Probe: Equatable, Sendable {
        /// 2xx: the route exists.
        case available
        /// 404: the server predates series.
        case absent
        /// Anything else (offline, 401, 403, 5xx): says nothing about the route.
        case inconclusive

        public init(error: Error) {
            if case let HLError.server(status, _, _) = error, status == 404 {
                self = .absent
            } else {
                self = .inconclusive
            }
        }
    }

    /// Whether the remembered answer opens the series surfaces.
    public static func isAvailable(defaults: UserDefaults = .standard) -> Bool {
        isAvailable(in: defaults.string(forKey: defaultsKey))
    }

    /// The same answer from a stored value (the `@AppStorage` string).
    public static func isAvailable(in stored: String?) -> Bool {
        stored == "1"
    }

    /// Remembers the outcome of one list read; an inconclusive read keeps
    /// whatever was known.
    public static func record(_ probe: Probe, defaults: UserDefaults = .standard) {
        switch probe {
        case .available: defaults.set("1", forKey: defaultsKey)
        case .absent: defaults.set("0", forKey: defaultsKey)
        case .inconclusive: break
        }
    }

    /// Called with every `/api/version` answer: a version other than the one
    /// the answer was learned on forgets it.
    public static func noteServerVersion(_ version: String, defaults: UserDefaults = .standard) {
        let previous = defaults.string(forKey: versionKey)
        guard previous != version else { return }
        defaults.set(version, forKey: versionKey)
        if previous != nil { defaults.removeObject(forKey: defaultsKey) }
    }

    /// A server switch: nothing about the previous host carries over.
    public static func forget(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        defaults.removeObject(forKey: versionKey)
    }
}
