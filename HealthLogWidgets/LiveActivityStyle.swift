import SwiftUI

/// **Extension-local copy.**
///
/// The Live-Activity / widget colour palette lives in the shared
/// `LiveActivityTokens.swift` (`LAColor`), compiled into both the app and
/// the extension so the surfaces match the app's documented Tonal-Mono
/// design system (no Dracula). This file now only carries the localised
/// copy helpers.
///
/// Localised copy for the Live Activity. Strings live in the extension's
/// own `Localizable.xcstrings` (EN + DE) so no hardcoded UI strings ship.
enum LAStrings {
    static var taken: LocalizedStringKey {
        "med.dose.action.take"
    }

    /// **v0.10 Walkthrough-2 LA2** — the relabel on the armed (pending-confirm)
    /// "Genommen" button: "Erneut tippen zum Bestätigen". The second tap on
    /// THIS state actually records the intake.
    static var confirmTaken: LocalizedStringKey {
        "la.med.action.taken.confirm"
    }

    /// VoiceOver hint for the armed confirm button — "Nochmal tippen, um die
    /// Einnahme zu bestätigen".
    static var confirmTakenHint: LocalizedStringKey {
        "la.med.action.taken.confirm.hint"
    }

    static var takenConfirmation: LocalizedStringKey {
        "med.dose.state.taken"
    }

    static var snoozed: LocalizedStringKey {
        "la.med.status.snoozed"
    }

    /// "fällig um HH:mm" — formats the scheduled time honouring the user's
    /// server `timeFormat` preference (12h / 24h / auto) carried in the
    /// ContentState (`W-B187`), so the Live-Activity clock matches the in-app
    /// card + home-screen widget instead of the raw device locale.
    static func dueAt(_ date: Date, timeFormatRaw: String) -> String {
        let time = (HLTimeFormat(rawValue: timeFormatRaw) ?? .auto).formatTime(date)
        return String(
            format: String(localized: "la.med.due_at", defaultValue: "due at %@"),
            time
        )
    }

    /// VoiceOver hint for the "Genommen" button — "Erfasst <Name> als
    /// eingenommen".
    static func takenHint(_ medicationName: String) -> String {
        String(
            format: String(localized: "la.med.action.taken.hint", defaultValue: "Records %@ as taken"),
            medicationName
        )
    }

    /// VoiceOver label for the clock: the due time. A Live Activity renders
    /// only on an update, so "due in 4 minutes" was read out long after it
    /// stopped being true; the due time stays right on both sides of it.
    static func clockAccessibilityLabel(_ clock: DoseActivityClock, timeFormatRaw: String) -> String {
        dueAt(clock.target, timeFormatRaw: timeFormatRaw)
    }

    /// Confirmation accessibility label — "Genommen".
    static var takenAccessibility: LocalizedStringKey {
        "la.med.a11y.taken"
    }

    /// Under the clock, true before and after the due time ("to due time").
    static var aroundDueShort: LocalizedStringKey {
        "la.med.around_due_short"
    }

    /// #190 5.4 — what a stale Activity says: the shown state may be out of date.
    static var checkStatus: LocalizedStringKey {
        "la.med.check_status"
    }

    /// Short label next to the overdue (red) countdown — "überfällig".
    static var overdueShort: LocalizedStringKey {
        "la.med.overdue_short"
    }

    /// **The caption under the clock**, for both Activities. It reads nothing
    /// from the time of the render (``DoseActivityClock``).
    static func clockCaption(_ caption: DoseActivityClock.Caption) -> LocalizedStringKey {
        switch caption {
        case .aroundDue: aroundDueShort
        case .due: "la.relay.status.due"
        case .overdue: overdueShort
        case .snoozed: snoozed
        }
    }
}
