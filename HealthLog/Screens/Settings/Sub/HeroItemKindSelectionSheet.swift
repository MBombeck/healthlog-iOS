import SwiftUI

/// **CU-34 (Brief C6) — the Today hero-item picker.**
///
/// Lets the user say which of the eight ``HeroItemKind``s may surface under
/// "Worth a look" on Today. On Save it hands the chosen kinds back to the
/// caller, which persists them via
/// ``DashboardLayoutStore/setEnabledHeroItemKinds(_:)`` (the widgets PUT with
/// the preserve-when-absent contract, `baseUpdatedAt`-guarded).
///
/// **Switching everything off is a legal, deliberate choice** — it is not a
/// disabled Save. The server distinguishes an explicit empty set ("show
/// nothing") from an omitted field ("keep what is stored"), so the sheet must
/// let the user reach the empty set; the footnote below says what it will mean
/// instead of the UI silently refusing.
///
/// This sheet CONFIGURES the rail. It does not build or render rail entries —
/// that data path belongs to the Today surface and is deliberately untouched
/// here.
struct HeroItemKindSelectionSheet: View {
    /// The kinds currently enabled, used to pre-check the rows.
    let initialSelection: [HeroItemKind]
    /// The kinds this sheet offers, in the order of its rows: the eight of
    /// "Worth a look", or the ask card's five categories (server 1.50).
    let offered: [HeroItemKind]
    /// The ask card's switches: its title, and the note about what always asks.
    let asksCard: Bool
    /// Called with the new set when the user saves. May be EMPTY — see above.
    let onSave: ([HeroItemKind]) -> Void

    @State private var selection: Set<HeroItemKind>

    init(
        initialSelection: [HeroItemKind],
        offered: [HeroItemKind] = HeroItemKind.railKinds,
        asksCard: Bool = false,
        onSave: @escaping ([HeroItemKind]) -> Void
    ) {
        self.initialSelection = initialSelection
        self.offered = offered
        self.asksCard = asksCard
        self.onSave = onSave
        _selection = State(initialValue: Set(initialSelection))
    }

    /// What a save stores: the offered kinds as chosen, every other kind as
    /// it was. A kind the sheet does not show is never switched by it.
    nonisolated static func saved(
        selection: Set<HeroItemKind>,
        offered: [HeroItemKind],
        stored: [HeroItemKind]
    ) -> [HeroItemKind] {
        let shown = Set(offered)
        let kept = Set(stored).subtracting(shown)
        return HeroItemKind.allCases.filter { shown.contains($0) ? selection.contains($0) : kept.contains($0) }
    }

    var body: some View {
        HLSheetScaffold(
            asksCard ? "daily.morning.toDo" : "settings.dashboard.heroItems.sheetTitle",
            size: .standard,
            action: .save {
                onSave(Self.saved(selection: selection, offered: offered, stored: initialSelection))
                return true
            },
            isDirty: selection != Set(initialSelection)
        ) {
            HLPage {
                // UI-Standard R3 — der einleitende Satz ist gefallen. Er
                // trug denselben Katalogschlüssel wie der Karten-Subtitle
                // auf „Aussehen", der dieses Sheet öffnet: der Nutzer las
                // ihn zweimal in derselben Interaktion. Die Heimat ist die
                // Karte *vor* der Entscheidung, nicht das Sheet danach.
                HLCard(layout: .rows) {
                    ForEach(offered, id: \.self) { kind in
                        row(for: kind)
                    }
                }

                footnotes
            }
        }
    }

    private func row(for kind: HeroItemKind) -> some View {
        let isSelected = selection.contains(kind)
        return HLChoiceRow(title: Text(kind.label), isSelected: isSelected, mode: .multiple) {
            if isSelected {
                selection.remove(kind)
            } else {
                selection.insert(kind)
            }
        }
        .accessibilityIdentifier("settings.heroItems.\(kind.rawValue)")
    }

    /// One honest note rather than a disabled button: what an empty selection
    /// does. It is zustandsabhängig (only visible when the selection *is*
    /// empty) and names a consequence the UI cannot show by itself — R2
    /// Kategorie „Folge", und damit die einzige Fußnote, die hier bleibt.
    ///
    /// **UI-Standard R4 —** die zweite Fußnote („Benachrichtigungseinstellungen
    /// werden separat verwaltet.") ist gefallen. Sie war ein Wegweiser ohne
    /// Ziel: sie nannte weder, wo diese Einstellungen liegen, noch bot sie
    /// einen Absprung an. Nach R4 gehört dorthin ein tippbares Element oder
    /// nichts.
    @ViewBuilder
    private var footnotes: some View {
        if asksCard {
            // What the switches cannot switch off, as the web says it.
            Text("settings.dashboard.asks.alwaysShown")
                .hlText(.rowSubtitle)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, HLSpace.sm)
                .accessibilityIdentifier("settings.heroItems.alwaysShownNote")
        } else if selection.isEmpty {
            Text(String(
                localized: "With nothing selected, Today shows no highlights at all.",
                comment: "Today hero item picker — empty-selection note"
            ))
            .hlText(.rowSubtitle)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, HLSpace.sm)
            .accessibilityIdentifier("settings.heroItems.emptyNote")
        }
    }
}
