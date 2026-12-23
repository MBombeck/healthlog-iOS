import Foundation
import Observation

/// **One string of the user defaults as a value a view can watch, and only
/// that string.**
///
/// `@AppStorage` with a key that contains a dot ("hl.server.featureKeys", as
/// every key of this app does) runs the view that holds it on EVERY write to
/// the user defaults, whatever key was written. Measured in
/// `InsightsPagerRenderBudgetTests`: one unrelated write ran every built
/// Insights page, each with all its charts, and so did the end of the Health
/// history mirror, which leaves one run-once marker behind.
///
/// This holds the string and changes it only when the stored string differs.
/// A view that reads ``value`` in its body runs when its key changed and at
/// no other time.
@MainActor
@Observable
final class ObservedDefaultsString {
    private(set) var value: String?

    @ObservationIgnored private let key: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var token: (any NSObjectProtocol)?

    init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
        value = defaults.string(forKey: key)
        token = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Reads the stored string and publishes it when it is another one.
    func refresh() {
        let stored = defaults.string(forKey: key)
        if stored != value { value = stored }
    }
}

extension ServerFeatureKeys {
    /// The remembered capability keys, for views (``ObservedDefaultsString``).
    @MainActor static let observed = ObservedDefaultsString(key: defaultsKey)
}

extension KnownServerVersion {
    /// The remembered server version, for views (``ObservedDefaultsString``).
    @MainActor static let observed = ObservedDefaultsString(key: defaultsKey)
}

extension TreatmentSeriesCapability {
    /// The remembered treatment-series capability, for views
    /// (``ObservedDefaultsString``).
    @MainActor static let observed = ObservedDefaultsString(key: defaultsKey)
}

extension HLWeekStart {
    /// The account's week start choice (`weekStart`), for views
    /// (``ObservedDefaultsString``). `nil` from a server before 1.51.
    @MainActor static let observed = ObservedDefaultsString(key: defaultsKey)

    /// The first weekday a calendar or weekday row starts on now: the pinned
    /// day, the device's under `AUTO`, `fallback` (what the view always did)
    /// while the server has said nothing.
    @MainActor static func observedDisplayFirstWeekday(fallback: Int) -> Int {
        displayFirstWeekday(stored: stored(in: observed.value)) ?? fallback
    }
}
