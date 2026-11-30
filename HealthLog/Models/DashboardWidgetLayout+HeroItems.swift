import Foundation

// CU-34 (Brief C6) — the Today-hero-item slice of the widgets layout. Its own
// file (file-length discipline, and it keeps the score-ring slice untouched);
// the wire field itself lives on `DashboardWidgetLayout` with the contract
// doc-comment.

public extension DashboardWidgetLayout {
    /// **Set which item kinds may appear in the Today hero rail.**
    ///
    /// Returns the whole layout with the new `enabledHeroItemKinds`. Its save
    /// is the one that sends the field (``wireBody(sending:)``); every other
    /// save leaves it out, so the server preserves what is stored. Widgets,
    /// version and the other preferences ride through untouched.
    ///
    /// Passing an **empty array is meaningful and is not the same as not
    /// calling this at all**: it produces a layout whose save carries
    /// `"enabledHeroItemKinds": []`, which the server reads as "no kind may
    /// appear" — the rail stays empty. "Leave it alone" is expressed by simply
    /// not going through this helper.
    ///
    /// Deduped and re-ordered into the canonical ``HeroItemKind/allCases``
    /// sequence, mirroring the server's `coerceEnabledHeroItemKinds`
    /// (`dashboard-layout.ts:559-566`) so the optimistic local layout is
    /// byte-equal to what the next GET echoes.
    func settingEnabledHeroItemKinds(_ kinds: [HeroItemKind]) -> DashboardWidgetLayout {
        let enabled = Set(kinds)
        // Kinds this build cannot name stay enabled: the picker never
        // showed them, so saving it must not switch them off on the server.
        let unknownKept = unknownRawValues(enabledHeroItemKinds) { HeroItemKind(rawValue: $0) != nil }
        return changing(
            enabledHeroItemKinds: HeroItemKind.allCases
                .filter(enabled.contains)
                .map(\.rawValue) + unknownKept
        )
    }

    /// The kinds currently allowed in the Today hero rail, parsed back into the
    /// closed set (unknown/future tokens ignored) and canonically ordered.
    ///
    /// A `nil` field resolves to **every** kind, not to none: the server's own
    /// resolver treats missing legacy data as "all current kinds enabled"
    /// (`dashboard-layout.ts:559-560`), and a client that guessed "none" would
    /// paint an empty picker for a user whose rail is in fact fully on. An
    /// explicitly stored `[]` stays `[]` — that is the user's "all off".
    var resolvedEnabledHeroItemKinds: [HeroItemKind] {
        guard let enabledHeroItemKinds else { return HeroItemKind.allCases }
        let enabled = Set(enabledHeroItemKinds.compactMap(HeroItemKind.init(rawValue:)))
        return HeroItemKind.allCases.filter(enabled.contains)
    }

    /// True when the layout carries an explicit choice, as opposed to a server
    /// too old to know the field. Lets a surface tell "the user switched
    /// everything off" apart from "we have no idea" without inspecting the raw
    /// optional at the call site.
    var hasExplicitHeroItemKindSelection: Bool {
        enabledHeroItemKinds != nil
    }

    /// **Show or hide the top card of Today** (`todayCardVisible`): the whole
    /// layout with that one change. Its save sends the field, no other does.
    func settingTodayCardVisible(_ visible: Bool) -> DashboardWidgetLayout {
        changing(todayCardVisible: visible)
    }

    /// Whether the top card of Today stands: only an explicit `false` hides
    /// it, an absent field (an older server) shows it.
    var resolvedTodayCardVisible: Bool {
        todayCardVisible != false
    }
}
