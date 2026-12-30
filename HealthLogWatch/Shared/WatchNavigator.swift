import Foundation
import Observation

/// The pages of the watch app.
enum WatchTab: Hashable {
    case medications
    case mood
    case measure
}

/// A page a widget opened over the tabs: a ring (#370) or a value (#369).
enum WatchPage: Hashable, Identifiable {
    case ring(WidgetRingKind)
    case value(String)

    var id: Self {
        self
    }
}

/// **#371 — where the watch app stands.** One shared object, because a
/// control opens the app through an app intent, which runs in the app and has
/// no view to talk to. The page reads it as soon as it is there, so it works
/// for an app that was not running as well.
@MainActor
@Observable
final class WatchNavigator {
    static let shared = WatchNavigator()

    var tab: WatchTab = .medications
    /// The entry open on the Log page.
    var entries: [WatchEntryVisit] = [] {
        didSet { if entries != oldValue { dialledAt = nil } }
    }

    /// The page over the tabs.
    var page: WatchPage?

    /// When the open entry's number was last changed, `nil` while it is empty.
    @ObservationIgnored private var dialledAt: Date?

    /// Follows a complication's link; an unknown one changes nothing.
    func open(_ url: URL) {
        if let route = WatchRoute(url: url) { open(route) }
    }

    func open(_ route: WatchRoute, at now: Date = Date()) {
        page = nil
        switch route {
        case .medications: tab = .medications
        case .mood: tab = .mood
        case .measure: tab = .measure
        // Over the page that is open; what stands there stays.
        case let .ring(kind):
            page = .ring(kind)
            return
        case let .value(id):
            page = .value(id)
            return
        }
        entries = WatchEntryVisit.path(entries, dialledAt: dialledAt, opening: route, at: now)
    }

    /// The crown or a step changed the open entry.
    func entryWasDialled(at now: Date = Date()) {
        dialledAt = now
    }

    /// The app came back to the front, by its icon or a raised wrist: an
    /// entry left with an old number is closed.
    func returned(at now: Date = Date()) {
        let path = WatchEntryVisit.path(entries, dialledAt: dialledAt, returningAt: now)
        if path != entries { entries = path }
    }

    /// A row of the Log page.
    func openEntry(_ kind: WatchMeasurementKind, at now: Date = Date()) {
        entries = [WatchEntryVisit(kind: kind, openedAt: now)]
    }
}
