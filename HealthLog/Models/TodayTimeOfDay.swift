import Foundation

/// **The score row follows the time of day** (#361), as pure functions.
///
/// From five to twelve the scores of the night, the sleep score and readiness,
/// stand before the rest; for the other hours the usual order stands. That is
/// the whole of it: cards and tiles never move, and the widget "My rings"
/// keeps the usual order at every hour.
///
/// - **The person's order wins.** A row ordered by hand is never touched
///   (``ringsFollow(isRowChoosable:chosen:layout:)``).
/// - **All or nothing.** Both rings need a value from today; where one is
///   missing the usual order stands (``lead(isMorning:fromToday:)``).
/// - **Nothing moves while the page is open.** The order is taken when the
///   page is opened and kept until the next opening (``Opening``).
/// - **Off until the maintainer releases it** (``isOn``). Off, the row stands
///   as it always did.
public enum TodayTimeOfDay {
    /// The one switch.
    public static let isOn = false

    /// The rings that step forward in the morning: what the night says.
    public static let nightRings: [HeroRingID] = [.sleepScore, .readiness]

    /// Five to twelve on the person's clock. Noon is where the server's
    /// morning read stops waiting for the night (`SLEEP_PENDING_LEAD_UNTIL_HOUR`).
    public static func isMorning(at date: Date, calendar: Calendar = .current) -> Bool {
        (5 ..< 12).contains(calendar.component(.hour, from: date))
    }

    /// The rings that lead now: ``nightRings`` in the morning when each of
    /// them has a value from today, otherwise none.
    public static func lead(isMorning: Bool, fromToday: Set<HeroRingID>) -> [HeroRingID] {
        isMorning && fromToday.isSuperset(of: nightRings) ? nightRings : []
    }

    /// Whether the score row may follow the day: only while nobody ordered it.
    ///
    /// `isRowChoosable`: the server lists ``ServerFeatureKey/dashboardHeroRings``.
    /// Before 1.51 it does not, the row is the same for everyone and there is
    /// no order to respect.
    ///
    /// From 1.51 on every order saved for the row leaves its mark
    /// (``DashboardWidgetLayout/heroRingsVersion``). Without the mark the row
    /// follows where the layout holds a default (``HeroRingChoice/neverChosen``):
    /// today's, or the one of 1.50, which that server wrote with every save of
    /// the layout, whatever was changed. The same rings can also have been
    /// picked under 1.50; that was the choice of scores for Insights and
    /// ordered nothing on Home. Any other set or order stays as it is, marked
    /// or not. `chosen` (the server's resolved choice) and the layout's order
    /// are `nil` while not read; nothing moves on a guess. The layout's order
    /// is read by the server's rule, since a copy kept from 1.50 still holds
    /// that default unfilled.
    public static func ringsFollow(isRowChoosable: Bool, chosen: [HeroRingID]?, layout: DashboardWidgetLayout) -> Bool {
        guard isRowChoosable else { return true }
        guard layout.heroRingsVersion == nil, let order = layout.heroRingOrder else { return false }
        let stored = HeroRingChoice.chosen(resolved: nil, storedOrder: order)
        return chosen == stored && HeroRingChoice.neverChosen.contains(stored)
    }

    /// The order of one opening of the page.
    ///
    /// What is not known at that moment (the night, the layout) leaves the
    /// usual order for this opening; its late arrival and noon change nothing.
    /// The next opening, from another page or from the background, decides
    /// anew.
    public struct Opening: Equatable, Sendable {
        /// What leads; empty for the usual order, `nil` while the page is
        /// not open.
        public private(set) var lead: [HeroRingID]?

        public init() {}

        /// The row is drawn. Counts the first time only.
        public mutating func drawn(lead candidates: [HeroRingID]) {
            if lead == nil { lead = candidates }
        }

        /// The app is back from the background with the page open. Behind
        /// another page nothing is decided: that one is still to be opened.
        public mutating func returned(lead candidates: [HeroRingID]) {
            if lead != nil { lead = candidates }
        }

        /// The page is left: another tab, a pushed page.
        public mutating func left() {
            lead = nil
        }

        /// `items` with the leading rings first, the rest in their order;
        /// nothing is added or dropped. An order the person saves meanwhile
        /// (`follows` turns false) counts at once.
        public func order<Item>(_ items: [Item], follows: Bool, ring: (Item) -> HeroRingID) -> [Item] {
            guard follows, let lead, !lead.isEmpty else { return items }
            let front = lead.compactMap { wanted in items.first { ring($0) == wanted } }
            return front + items.filter { !lead.contains(ring($0)) }
        }
    }
}
