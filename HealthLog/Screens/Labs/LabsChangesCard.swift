import SwiftUI

/// v1.25 — the "what changed since your last panel" awareness card.
///
/// Renders `GET /api/insights/labs-changes` (`InsightsLabsChangesDTO`): the
/// per-analyte signed delta between the user's two most-recent numeric lab
/// panels, each tagged with the latest value's reference-band standing.
/// **Server-authoritative, render-don't-recompute** — the delta + status arrive
/// already finished; iOS only paints them.
///
/// **Neutral framing** ("A change is not a diagnosis") mirrors the server's
/// register. The card **self-suppresses** when there are fewer than two panels
/// or no shared analyte. Mounted at the top of `LabsScreen`'s list.
struct LabsChangesCard: View {
    let changes: InsightsLabsChangesDTO?
    /// Tap on the dismiss "x". `nil` hides the affordance
    /// (e.g. previews); the host wires this to persist the dismissal keyed on the
    /// current panel date so the banner re-shows when a newer panel lands.
    var onDismiss: (() -> Void)?

    var body: some View {
        if let changes, changes.hasContent {
            // The since line is already localized at run time; as a key it
            // finds no entry and reads as itself.
            HLCard(
                "clinicalSignals.labs.title",
                subtitle: sinceLine.map { LocalizedStringKey($0) },
                layout: .rows,
                trailing: {
                    if let onDismiss {
                        HLDismissButton(label: "clinicalSignals.labs.dismiss", action: onDismiss)
                            .accessibilityIdentifier("labs.clinicalSignals.dismiss")
                    }
                },
                content: {
                    ForEach(changes.changes) { change in
                        ChangeRow(change: change)
                    }
                }
            )
            .accessibilityIdentifier("labs.clinicalSignals.changes")
        }
    }

    private var sinceLine: String? {
        guard let latest = changes?.latestDate, let previous = changes?.previousDate else { return nil }
        return String(format: String(localized: "clinicalSignals.labs.since"), latest, previous)
    }
}

/// One analyte delta row: name, the signed delta as its detail line, the
/// latest value and the NEUTRAL range as quiet text (the Labs mapping).
private struct ChangeRow: View {
    let change: InsightsLabsChangesDTO.Change

    var body: some View {
        HLRow(
            title: Text(verbatim: change.analyte),
            detail: Text(verbatim: deltaLine),
            value: Text(verbatim: valueLabel),
            status: LabRangeStatus(rawValue: change.status)?.rowStatus
        )
        .accessibilityLabel(accessibilityText)
    }

    private var valueLabel: String {
        LabsChangesCard.valueLabel(change)
    }

    private var deltaLine: String {
        LabsChangesCard.deltaLine(change)
    }

    private var accessibilityText: String {
        let status = LabRangeStatus(rawValue: change.status)?.localizedLabel ?? ""
        return "\(change.analyte). \(valueLabel). \(deltaLine). \(status)"
    }
}

extension LabsChangesCard {
    /// The latest value with its unit, every digit the server sent (TSH
    /// 0.004 is not "0.01").
    static func valueLabel(_ change: InsightsLabsChangesDTO.Change) -> String {
        LabUnit.appending(change.unit, to: format(change.latest))
    }

    /// Signed delta with an explicit +/− and, when it moved, the direction
    /// glyph. An unchanged value carries no arrow (no "→" in
    /// visible text).
    static func deltaLine(_ change: InsightsLabsChangesDTO.Change) -> String {
        let glyph = switch change.direction {
        case "up": "↑ "
        case "down": "↓ "
        default: ""
        }
        let signed = (change.delta > 0 ? "+" : "") + format(change.delta)
        let previous = format(change.previous)
        return "\(glyph)\(signed), \(String(localized: "clinicalSignals.labs.previous")) \(previous)"
    }

    /// The server already rounded these, so the app prints what it holds.
    static func format(_ value: Double) -> String {
        RecordedNumber.text(value)
    }
}

// MARK: - Dismissal persistence

/// **Device-local dismissal for the labs-changes banner.**
///
/// The operator likes the banner but wants to make it go away — especially when
/// the panel is very old. We persist the `latestDate` (`YYYY-MM-DD`) of the panel
/// the banner was dismissed for. The card stays hidden while the current
/// `latestDate` matches the stored value; a NEWER panel carries a different
/// `latestDate`, so the banner naturally re-shows once fresh labs arrive (the
/// re-show mechanism the brief asks to keep).
///
/// **Storage tier — UserDefaults (device-local UI pref).** No PHI: a single
/// date-string. Mirrors the `ThresholdNudgePrefStore` / `LockScreenPrivacy`
/// precedent for per-device UI state the server does not own.
enum LabsChangesDismissStore {
    /// UserDefaults key for the dismissed panel date.
    static let dismissedPanelKey = "hl.labs.changesBanner.dismissedPanelDate.v1"

    /// The `latestDate` the banner was last dismissed for, or `nil` when never
    /// dismissed.
    static func dismissedPanelDate(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: dismissedPanelKey)
    }

    /// Persist (or clear) the dismissed panel date.
    static func setDismissedPanelDate(_ date: String?, defaults: UserDefaults = .standard) {
        if let date {
            defaults.set(date, forKey: dismissedPanelKey)
        } else {
            defaults.removeObject(forKey: dismissedPanelKey)
        }
    }
}

/// **The card as a hint of the account** (server 1.50.0, #1644: family
/// `labs-changes` under the key `account.dismissed-hints`, id
/// `labs-changes.<latestDate>` with `latestDate` of
/// `GET /api/insights/labs-changes`).
///
/// Closed when that id or the bare family is on the account's list
/// (``DismissedHints/isDismissed(_:in:)``): a panel closed on the web or on
/// another device stays closed here, and closing it here closes it there. A
/// newer panel has another day and so another id: the card comes back.
///
/// On a server without the key nothing is asked or written
/// (``DismissedHintsStore/isAvailable``) and the Labs banner keeps its
/// device-local close (``LabsChangesDismissStore``), as before.
enum LabsChangesAccountHint {
    /// The hint of one panel; `nil` when the wire carried no date (that
    /// banner is closed on the device alone) or one the server would refuse.
    static func hint(latestDate: String?) -> DismissedHint? {
        latestDate.flatMap { DismissedHint(.labsChanges, member: $0) }
    }

    /// Whether the account has closed this panel's card.
    @MainActor
    static func isClosed(latestDate: String?, in hints: DismissedHintsStore?) -> Bool {
        guard let hints, let hint = hint(latestDate: latestDate) else { return false }
        return hints.isDismissed(hint)
    }

    /// Whether closing reaches the account: the server keeps closed hints
    /// and the panel has a day to name.
    @MainActor
    static func closesOnAccount(latestDate: String?, in hints: DismissedHintsStore?) -> Bool {
        hints?.isAvailable == true && hint(latestDate: latestDate) != nil
    }

    /// Closes the panel's card on the account; a no-op without the key.
    @MainActor
    static func close(latestDate: String?, in hints: DismissedHintsStore?) async {
        guard let hints, let hint = hint(latestDate: latestDate) else { return }
        await hints.dismiss(hint)
    }
}
