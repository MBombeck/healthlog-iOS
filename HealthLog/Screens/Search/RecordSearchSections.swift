import SwiftUI

/// The hits of the search over the record, as sections of a `List` (dev
/// #289): one section per kind, one row form for all of them. The page on the
/// phone and the sidebar of a wide window show the same block; only what a
/// tap does differs.
///
/// A further kind needs nothing here. Its name and symbol are one line in
/// ``RecordSearchWording``, and where it opens is read from its path.
struct RecordSearchSections: View {
    /// What a tap on a hit does.
    enum Opening {
        /// Pushes the page onto the stack the list stands on.
        case push
        /// Hands the page over: the sidebar opens it in the detail beside it.
        case action((RecordSearchPage) -> Void)
    }

    let store: RecordSearchStore
    let opening: Opening

    var body: some View {
        switch store.phase {
        case .idle:
            EmptyView()
        case .searching:
            HLAsyncListSkeletonRows()
        case .waiting:
            note {
                HLInlineProgress("search.waiting")
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("search.waiting")
            }
        case .failed where store.isRefused:
            note { HLEmptyState(icon: HLTabHeaderAction.searchSymbol, title: "search.unavailable") }
        case .failed:
            note { HLErrorState { store.retry() } }
        case let .loaded(answer):
            if answer.groups.isEmpty {
                note {
                    HLEmptyState(icon: HLTabHeaderAction.searchSymbol, title: "No matches")
                        .accessibilityIdentifier("search.noMatches")
                }
            }
            ForEach(answer.groups) { group in
                Section {
                    ForEach(store.shownHits(of: group)) { hit in
                        if let page = hit.page { row(hit, page: page) }
                    }
                    if store.canShowMore(of: group) || store.isLoadingMore(of: group) {
                        HLLoadMoreRow(hasMore: true, isLoading: store.isLoadingMore(of: group)) {
                            store.showMore(of: group)
                        }
                    }
                } header: {
                    HLSectionHeader(RecordSearchWording.title(of: group.kind))
                }
                // The hits of the word before, dimmed as the timeline dims its
                // days while it reads the next ones.
                .opacity(store.showsEarlierWord ? 0.7 : 1)
            }
            if store.isCutShort(answer) {
                note { HLEmptyNote("search.narrow") }
            }
        }
    }

    /// What the search has to say stands on the page itself, not in a card.
    private func note(@ViewBuilder _ content: () -> some View) -> some View {
        Section {
            content()
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        .selectionDisabled()
    }

    private func row(_ hit: RecordSearchHit, page: RecordSearchPage) -> some View {
        Group {
            switch opening {
            case .push:
                RecordSearchRow(hit: hit)
                    .hlRowLink(inList: true, value: page)
            case let .action(open):
                HLRowButton { open(page) } label: { RecordSearchRow(hit: hit) }
            }
        }
        .accessibilityIdentifier("search.hit.\(hit.kind.rawValue)")
    }
}

/// One hit, whatever it is: the symbol of its kind, its name, and one line
/// with its day and what stands beside it. The words that matched are heavier.
struct RecordSearchRow: View {
    let hit: RecordSearchHit

    var body: some View {
        HLRow(
            title: RecordSearchWording.title(of: hit),
            detail: RecordSearchWording.detail(of: hit).map { Text($0) }
        ) {
            HLRowGlyph(symbol: RecordSearchWording.symbol(of: hit.kind))
        }
    }
}

/// How the hits are named. The one table a new kind is added to; without a
/// line of its own it stands under "Other" and still opens.
@MainActor
enum RecordSearchWording {
    private struct Naming {
        let title: LocalizedStringKey
        let symbol: String
    }

    /// The names of the places the hits open in and the symbols of their rows,
    /// so one thing reads the same here, in its own list and in "Related".
    private static let names: [RecordSearchKind: Naming] = [
        .visit: Naming(title: "visits.title", symbol: VisitsPresentation.symbol),
        .condition: Naming(title: "illness.journal.title", symbol: RelatedLink.Kind.conditionEpisode.icon),
        .document: Naming(title: "documents.list.title", symbol: RelatedLink.Kind.document.icon),
        .vaccination: Naming(title: "vaccinations.title", symbol: VaccinationsPresentation.symbol),
        .lab: Naming(title: "labs.list.title", symbol: MoreScreen.Layout.labsRow.icon),
        .imaging: Naming(title: "imaging.title", symbol: ImagingSymbols.module),
        .medication: Naming(title: "Medications", symbol: RelatedLink.Kind.medication.icon),
        .symptom: Naming(title: "timeline.choices.symptoms", symbol: MoreScreen.Layout.illnessRow.icon),
        .workout: Naming(title: "Workouts", symbol: MoreScreen.Layout.workoutsRow.icon),
        .note: Naming(title: "Notes", symbol: "note.text")
    ]

    static func title(of kind: RecordSearchKind) -> LocalizedStringKey {
        names[kind]?.title ?? "search.other"
    }

    static func symbol(of kind: RecordSearchKind) -> String {
        names[kind]?.symbol ?? HLTabHeaderAction.searchSymbol
    }

    static func isNamed(_ kind: RecordSearchKind) -> Bool {
        names[kind] != nil
    }

    /// The record's own name, else what the note was written on, else its kind.
    static func title(of hit: RecordSearchHit) -> Text {
        if let title = hit.title, !title.text.isEmpty { return Text(title.emphasised) }
        switch hit.source {
        case "mood": return Text("Mood")
        case "measurement": return Text("Measurements")
        default: return Text(title(of: hit.kind))
        }
    }

    /// The day, then the passage the word was found in when neither the name
    /// nor the facts show it, else the facts.
    static func detail(of hit: RecordSearchHit) -> AttributedString? {
        var parts: [AttributedString] = []
        if let day = RelatedRecordFormat.date(hit.day) { parts.append(AttributedString(day)) }
        let isExplained = hit.title?.isMarked == true || hit.context.contains(where: \.isMarked)
        if let snippet = hit.snippet, !isExplained {
            parts.append(snippet.startingNearMatch().emphasised)
        } else {
            parts += hit.context.filter { !$0.text.isEmpty }.map(\.emphasised)
        }
        guard var line = parts.first else { return nil }
        for part in parts.dropFirst() {
            line += AttributedString(", ") + part
        }
        return line
    }
}
