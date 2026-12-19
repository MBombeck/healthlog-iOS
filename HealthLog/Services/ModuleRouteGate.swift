import Foundation
import Synchronization

/// **No request to a module that is off** (#240).
///
/// The server refuses every route it binds to a module with a `403` while the
/// module is off for the record: `module.disabled` for most, `cycle.disabled`,
/// `illness.disabled` and `seizures.disabled` for the verticals with their own
/// guard. Asking anyway costs a request, a log line on the server and, in a
/// background pass, the same refusal again on the next wake. The production
/// log counted 221 of them for `GET /api/cycle/day-logs` in one week.
///
/// `APIClient` asks this gate before anything goes out and throws
/// ``HLError/moduleDisabled(_:)`` itself, exactly what the server would have
/// answered, so every caller keeps the handling it already has for the 403.
///
/// The map is the `modules` booleans of `GET /api/auth/me`, pushed in by
/// ``ModuleGate`` on every change and seeded at launch from the App Group
/// copy (``ModuleStateMirror``), so a cold start is gated before the first
/// `/api/auth/me` has answered. Only an explicit `false` closes a route: a
/// missing map or a missing key is on, as in ``ModuleGate/isEnabled(_:)``.
///
/// Thread-safe and synchronous on purpose: ``ModuleGate`` writes it on the
/// main actor in the same tick the map changes, so a module switched on is
/// asked for by the very next request.
public final class ModuleRouteGate: Sendable {
    private let state: Mutex<[String: Bool]?>

    public init(modules: [String: Bool]? = nil) {
        state = Mutex(modules)
    }

    /// Replaces the map (``ModuleGate`` on every change, `nil` on logout).
    public func update(modules: [String: Bool]?) {
        state.withLock { $0 = modules }
    }

    /// Whether `key` is off: only an explicit `false`.
    public func isOff(_ key: ModuleKey) -> Bool {
        state.withLock { $0?[key.wireKey] == false }
    }

    /// The module that keeps `path` from going out, or `nil`.
    public func blockingModule(for path: String) -> ModuleKey? {
        let modules = Self.modules(for: path)
        guard !modules.isEmpty else { return nil }
        return state.withLock { map in
            modules.first { map?[$0.wireKey] == false }
        }
    }

    // MARK: - The route table

    /// The modules the server checks for `path` (query and fragment ignored).
    ///
    /// Mirrors the guards of the server routes (`requireModuleEnabled`,
    /// `requireCycleEnabled`, `requireIllnessEnabled`,
    /// `requireSeizuresEnabled`, release 1.51.0). Modules the server gates
    /// only on the surface (vaccinations, imaging, medications, glucose) and
    /// the routes that pick their module from the query
    /// (`/api/insights/derived`, `metric-status`, `score-history`) are not
    /// listed: those keep answering.
    public nonisolated static func modules(for path: String) -> [ModuleKey] {
        let route = String(path.prefix { $0 != "?" && $0 != "#" })
        var found: [ModuleKey] = []
        for (prefix, module) in prefixes where matches(route, prefix) && !found.contains(module) {
            found.append(module)
        }
        if route.hasPrefix("/api/biomarkers/"), route.hasSuffix("/series") {
            found.append(.labs)
        }
        if route.hasPrefix("/api/medications/"), route.contains("/ingredients") {
            found.append(.nutrients)
        }
        if route.hasPrefix("/api/documents/inbound/"), route.hasSuffix("/lab-values") {
            found.append(.labs)
        }
        if route.hasPrefix("/api/insights/chat/"), route.contains("/attachments") {
            found.append(.inboundDocuments)
        }
        return found
    }

    private nonisolated static func matches(_ route: String, _ prefix: String) -> Bool {
        route == prefix || route.hasPrefix(prefix + "/")
    }

    /// Path prefix and the module its routes are refused under.
    private nonisolated static let prefixes: [(String, ModuleKey)] = [
        ("/api/cycle", .cycle),
        ("/api/illness", .illness),
        ("/api/symptoms", .illness),
        ("/api/seizures", .seizures),
        ("/api/documents/inbound", .inboundDocuments),
        ("/api/insights/chat/fenced", .inboundDocuments),
        ("/api/nutrients", .nutrients),
        ("/api/nutrition/meals", .nutrients),
        ("/api/environment", .environment),
        ("/api/dawarich", .environment),
        ("/api/mental-health", .mentalHealth),
        ("/api/mood/analytics", .mood),
        ("/api/mood/insights", .mood),
        ("/api/mood/linked-context", .mood),
        ("/api/mood/prognosis", .mood),
        ("/api/insights/mood-status", .mood),
        ("/api/sleep/night", .sleep),
        ("/api/sleep/rating", .sleep),
        ("/api/sleep/rhythm", .sleep),
        ("/api/insights/breathing-screening", .sleep),
        ("/api/workouts", .workouts),
        ("/api/activity/calendar", .workouts),
        ("/api/export/workouts", .workouts),
        ("/api/insights/labs-changes", .labs),
        ("/api/gamification/achievements", .achievements),
        ("/api/timeline", .timeline),
        ("/api/coach", .coach),
        ("/api/coach/about-me", .insights),
        ("/api/insights/coach/facts", .coach),
        ("/api/export/health-record", .doctorReport),
        ("/api/fhir", .doctorReport),
        ("/api/settings/report-schedule", .doctorReport)
    ]
}
