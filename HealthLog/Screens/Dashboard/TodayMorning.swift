import SwiftUI

/// **The morning read at the top of Home** (server 1.50.0, #203, server
/// PR #1534): the web's morning block takes the place of the Today hero and
/// is drawn from two reads, `GET /api/daily/morning` and the digest. Top to
/// bottom, as the server's specification has it:
///   1. the morning sentence (`lead.text`, final, shown as delivered) in the
///      hero's card, the compact health score ring beside it as the hero
///      draws it (``TodayHeroScoreRing``);
///   2. the cards `night` and `today_different` in the server's order, beside
///      each other where the column is wide enough, else one under the other;
///   3. "To do today", built here from the digest's rows as delivered: the
///      medications fact and the cycle day as text, then the `worthALook`
///      rows with their actions and swipe. Three stand, the rest unfolds in
///      place; "Worth a look" is not shown again.
///
/// Every card's name is the server's `title` when it sent one (worded for
/// `Accept-Language`); the app's own names are only the fallback. The lines
/// of the server's cards stay text, a card leads only through its `href`. "Show the top card" off
/// (`todayCardVisible`) hides the whole block on Home.
///
/// Only against a server that lists `daily.morning`; without it the hero
/// stands exactly as before (``DailyDigestStore/presentation``).
@MainActor
enum TodayMorningPresentation {
    // MARK: To do today

    /// The digest facts the morning keeps: the medications first, then the
    /// cycle. The night, the vitals, Rest mode and the visit are what the
    /// sentence and the two cards say now. Taken from the hero's own facts,
    /// so the compliance card under Home decides as before
    /// (``ComplianceRingCard/heroNamesMedications(_:)``).
    static func toDoFacts(_ digest: DailyDigest) -> [DailyDigest.TodayFact] {
        let facts = TodayHeroFacts.facts(digest)
        return facts.filter(MedicationDigestFilter.isMedicationFact) + facts.filter { $0.kind == "cycle" }
    }

    /// A fact row of "To do today": the server's name over its value,
    /// plain text.
    struct ToDoRow: Equatable {
        let title: String
        let detail: String?
        /// The medications fact: its main action takes the next dose.
        var isMedications = false
    }

    /// One row of "To do today": a fact as text, or a digest row as
    /// delivered (kind, itemKey, actions), drawn by the hint row of "Worth a
    /// look" with its actions and its swipe.
    enum ToDoEntry: Equatable {
        case fact(ToDoRow)
        case hint(DailyPriorityItem)

        /// What the row's identity is built from. Not unique on its own: two
        /// `worthALook` rows without an `itemKey` can share kind and link (and
        /// the server words both alike), which drew one row twice (beta 328,
        /// image 12). ``TodayMorningPresentation/ids(_:)`` makes it unique.
        var baseID: String {
            switch self {
            case let .fact(row): "fact:\(row.title)"
            case let .hint(item):
                item.itemKey.flatMap { $0.isEmpty ? nil : "key:\($0)" }
                    ?? "hint:\(item.kind):\(item.actions.first?.href ?? "")"
            }
        }
    }

    /// One identity per row, unique across the list: the row's ``ToDoEntry/baseID``,
    /// and for the second and every later row with the same base its
    /// occurrence (`#2`, `#3`). A row keeps its identity while the rows
    /// above it with another base leave, so the rows under a dismissed hint
    /// move up instead of being redrawn in its place.
    static func ids(_ entries: [ToDoEntry]) -> [String] {
        uniqueIDs(entries.map(\.baseID))
    }

    /// The rows that stand, each with its identity (taken over the whole
    /// list, so folding never renames a row).
    static func identifiedToDoEntries(_ entries: [ToDoEntry], expanded: Bool) -> [IdentifiedToDoEntry] {
        let all = zip(ids(entries), entries).map { IdentifiedToDoEntry(id: $0, entry: $1) }
        return expanded ? all : Array(all.prefix(toDoVisibleRows))
    }

    /// A row of "To do today" with its identity in the list.
    struct IdentifiedToDoEntry: Identifiable, Equatable {
        let id: String
        let entry: ToDoEntry
    }

    /// Unique identities from bases that may repeat: the first keeps its
    /// base, the n-th repeat gets `#n`. For every list of hints whose
    /// identity is derived from their content.
    nonisolated static func uniqueIDs(_ bases: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return bases.map { base in
            let count = (seen[base] ?? 0) + 1
            seen[base] = count
            return count == 1 ? base : "\(base)#\(count)"
        }
    }

    /// The rows in the server's order: the medications fact ("3 of 5
    /// taken", counted as the hero counts it), the cycle day, then the
    /// `worthALook` rows as the hero would show them.
    static func toDoEntries(
        _ digest: DailyDigest,
        medicationState: MedicationTodayState = .unknown,
        medicationLine: TodayMedicationLine = .none
    ) -> [ToDoEntry] {
        let facts = toDoFacts(digest).map { fact in
            // The medications say their next dose, not a count (Alex,
            // 28 Nov 2026); without one the server's words stand.
            let isMedications = MedicationDigestFilter.isMedicationFact(fact)
            let line = isMedications ? medicationLine.text() : nil
            return ToDoEntry.fact(ToDoRow(
                title: fact.label,
                detail: line ?? TodayHeroFacts.displayValue(fact, medicationState: medicationState),
                isMedications: isMedications
            ))
        }
        let hints = MedicationDigestFilter.visible(digest.rail, state: medicationState).map(ToDoEntry.hint)
        // A day without a dose has no fact, and last evening's may be open.
        if !toDoFacts(digest).contains(where: MedicationDigestFilter.isMedicationFact), medicationLine.isFromLastEvening {
            let row = ToDoRow(title: String(localized: "Medications"), detail: medicationLine.text(), isMedications: true)
            return [.fact(row)] + facts + hints
        }
        return facts + hints
    }

    /// How many rows stand before the rest unfolds.
    static let toDoVisibleRows = 3

    /// The rows that stand: three, or all of them once unfolded.
    static func shownToDoEntries(_ entries: [ToDoEntry], expanded: Bool) -> [ToDoEntry] {
        expanded ? entries : Array(entries.prefix(toDoVisibleRows))
    }

    /// Whether there is more than fits folded, so the link stands.
    static func toDoFolds(_ entries: [ToDoEntry]) -> Bool {
        entries.count > toDoVisibleRows
    }

    /// The third card's name: the server's `toDo.title`, else the app's.
    static func toDoTitle(_ morning: DailyMorning) -> String {
        morning.toDo?.title ?? String(localized: "daily.morning.toDo")
    }

    /// The sentence's row: beside the ring, above it at large text, or
    /// alone without a score.
    static func leadLayout(hasScore: Bool, stacked: Bool) -> TodayHeroReadLayout {
        TodayHeroReadLayout.resolve(hasScore: hasScore, hasLeftContent: true, stacked: stacked)
    }

    // MARK: Cards

    /// The card's name over its content: the server's `title` when it sent
    /// one, worded for the request's language. Without it the app names the
    /// card itself; a ring is then named after its score, so the number
    /// never stands without what it counts.
    static func title(for card: DailyMorning.Card) -> String {
        if let title = card.heading?.title { return title }
        if card.kindToken == .night { return String(localized: "Last night") }
        if card.ring != nil { return InsightsDerivedCopy.title(for: "READINESS") }
        return String(localized: "daily.morning.differentToday")
    }

    /// The score the card's ring shows: the sleep score on the night card,
    /// readiness on the other.
    static func ringMetric(for card: DailyMorning.Card) -> String {
        card.kindToken == .night ? "SLEEP_SCORE" : "READINESS"
    }

    /// The text in the ring: the number of a fresh score, the dash of the
    /// empty face otherwise (as the Insights readiness tile, never a number
    /// from older readings).
    static func ringValueText(_ ring: DailyMorning.Ring) -> String {
        ring.shownScore.map { String($0) } ?? HLScoreRingTone.trackOnlyMark
    }

    /// The ring's fill: a fresh score's share of 100, nothing otherwise.
    static func ringFraction(_ ring: DailyMorning.Ring) -> Double {
        guard let score = ring.shownScore else { return 0 }
        return max(0, min(1, Double(score) / 100))
    }

    /// What the ring shows: the track alone for a score that rests on an
    /// earlier day (spoken "not from today"), the server's band on a fresh
    /// one, neutral without a band (Rest mode), empty for a fresh ring
    /// without a number.
    static func ringTone(_ ring: DailyMorning.Ring) -> HLScoreRingTone {
        .resolve(serverBand: ring.shownBand, hasValue: ring.shownScore != nil || !ring.fresh, isFromToday: ring.fresh)
    }

    /// The lines under the card's name. Where a score rests on an earlier
    /// day and the server sent no line, the day it rests on stands there
    /// ("Werte vom 24.11."), so the empty face is never left unexplained.
    static func lines(
        for card: DailyMorning.Card,
        calendar: Calendar = .person,
        language: AppLanguage = .current
    ) -> [String] {
        let lines = card.lines.map(\.text).filter { !$0.isEmpty }
        guard lines.isEmpty, let ring = card.ring, !ring.fresh,
              let day = ring.asOfDay.flatMap({
                  WellnessScorePresentation.shortDayText($0, calendar: calendar, language: language)
              }) else { return lines }
        return [String(localized: "insights.score.valuesFrom \(day)")]
    }

    /// A device score on the vendor's own scale, "84 of 100" or "4 of 6".
    /// No band: the vendor's thresholds are not the app's to colour.
    static func sourceValueText(_ value: DailyMorning.SourceValue, language: AppLanguage = .current) -> String {
        let style = FloatingPointFormatStyle<Double>(locale: language.formattingLocale)
            .precision(.fractionLength(0 ... 1))
        return String(
            localized: "daily.morning.sourceValue \(value.value.formatted(style)) \(value.scaleMax.formatted(style))"
        )
    }

    /// What VoiceOver reads for the ring: the score's name with its number,
    /// or the name alone for a face without one (the lockup adds "not from
    /// today", the line names the day).
    static func ringAccessibilityLabel(for card: DailyMorning.Card) -> String? {
        guard let ring = card.ring else { return nil }
        let name = InsightsDerivedCopy.title(for: ringMetric(for: card))
        guard let score = ring.shownScore else { return name }
        return String(localized: "\(name) \(String(score)) of 100")
    }

    /// The whole card as one VoiceOver element: name, ring, lines, device
    /// scores, in the order they stand.
    static func accessibilityLabel(for card: DailyMorning.Card) -> String {
        var parts = [title(for: card)]
        if let label = ringAccessibilityLabel(for: card), let ring = card.ring {
            let spoken = HLScoreRingLockup.spokenLabel(label, tone: ringTone(ring), isLoad: false)
            // A face without a number is already named by the card's title:
            // the name is said once, with "not from today" where it applies.
            if label == parts[0] { parts[0] = spoken } else { parts.append(spoken) }
        }
        parts += lines(for: card)
        parts += card.sourceValues.map { "\($0.label), \(sourceValueText($0))" }
        return parts.joined(separator: ". ")
    }

    /// The hint of a card: where the tap leads ("Open Sleep score
    /// details"). A card that leads nowhere has none.
    static func accessibilityHint(for card: DailyMorning.Card) -> String? {
        accessibilityHint(for: target(for: card))
    }

    // MARK: Where a card leads

    /// The app page a card's `href` names. The score pages of the web
    /// (`/insights/scores/sleep`, `/insights/scores/readiness`) have their
    /// place on the Insights overview, where the score tiles open their
    /// detail; `/insights/recovery` opens the recovery pages; any other
    /// `/insights/<slug>` its metric page. A path without an app page opens
    /// nothing, never a dead tap into a web path.
    static func route(href: String) -> TodayHeroActionRoute {
        let path = href.prefix { $0 != "?" && $0 != "#" }
        guard path == "/insights" || path.hasPrefix("/insights/") else { return .none }
        if path.hasPrefix("/insights/scores/") { return .insightsOverview }
        return TodayHeroActionRoute.insightsSlug(from: String(path)).map { .insights(slug: $0) } ?? .insightsOverview
    }

    // MARK: Layout

    /// The narrowest a card gets beside another: the ring's column, the gap
    /// and a line of text. Two cards stand side by side from the page's
    /// tiles-first width on (``HLLayout/todayTilesFirstMinimum``); every
    /// phone and the open Duo keep one under the other.
    static let cardMinimumWidth: CGFloat = (HLLayout.todayTilesFirstMinimum - HLLayout.cardGap) / 2

    /// The grid of the cards at a text size: two at most, one from AX3 on.
    /// A single card takes the row (``HLAdaptiveGrid``: few tiles share it).
    static func grid(_ size: DynamicTypeSize) -> HLAdaptiveGrid {
        HLAdaptiveGrid(
            minimumTileWidth: cardMinimumWidth,
            maximumColumns: HLAdaptiveGrid.maximumColumns(2, at: size),
            maximumTileWidth: nil,
            spacing: HLLayout.cardGap
        )
    }
}

// MARK: - The sentence

/// The morning sentence in the hero's card, set as the hero sets its lead,
/// with the health score's compact ring beside it as the hero draws it.
/// Without a score the sentence takes the width.
struct TodayMorningLeadCard: View {
    let lead: DailyMorning.Lead
    let digest: DailyDigest
    let onRingTap: () -> Void
    /// The sentence opens the daily briefing.
    var onLeadTap: () -> Void = {}
    var isShortWindow = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HLCard {
            Group {
                // Every card of the morning opens with its heading, this
                // one too (Alex, 28 Nov 2026): the score it carries. Without
                // a score the sentence stands alone.
                if TodayHeroCard.availableScore(digest) != nil {
                    HLHomeCardStack(verbatim: TodayHeroCopy.scoreLabel) { row }
                } else {
                    row
                }
            }
            .frame(maxWidth: TodayLayout.heroReadMaximumWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var row: some View {
        switch TodayMorningPresentation.leadLayout(
            hasScore: TodayHeroCard.availableScore(digest) != nil,
            stacked: TodayLayout.stacksRead(dynamicTypeSize, isShortWindow: isShortWindow)
        ) {
        case .columnBesideRing:
            // Top-aligned: the sentence starts right under the heading, at
            // the start page's one heading gap, never at the ring's middle.
            HStack(alignment: .top, spacing: HLLayout.cardGap) {
                sentence
                ring
                    .frame(width: TodayHeroCard.ringColumnWidth)
            }
        case .columnAboveRing:
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                sentence
                ring
                    .frame(maxWidth: .infinity)
            }
        default:
            sentence
        }
    }

    private var ring: some View {
        TodayHeroScoreRing(digest: digest, onTap: onRingTap)
    }

    private var sentence: some View {
        TodayLeadSentence(
            text: lead.text,
            lineLimit: TodayLayout.leadLineLimit(
                isShortWindow: isShortWindow,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            ),
            onOpenBriefing: onLeadTap,
            accessibilityIdentifier: "dashboard.morning.lead"
        )
    }
}

// MARK: - The cards

/// The morning's cards in the server's order, beside each other where the
/// column holds two.
struct TodayMorningCards: View {
    let cards: [DailyMorning.Card]
    var isShortWindow = false
    let onOpen: (TodayMorningTarget) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !cards.isEmpty {
            let layout = TodayMorningPresentation.grid(dynamicTypeSize)
            layout {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    TodayMorningCard(card: card, isShortWindow: isShortWindow, onOpen: onOpen)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dashboard.morning.cards")
        }
    }
}

/// One morning card: its heading, then the hero's read row (the lines and
/// the device scores on the left, the score ring on the right). The whole
/// card opens its page (``TodayMorningPresentation/target(for:)``); a line
/// the server links opens its own page, offered to VoiceOver as an action.
struct TodayMorningCard: View {
    let card: DailyMorning.Card
    var isShortWindow = false
    let onOpen: (TodayMorningTarget) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var target: TodayMorningTarget {
        TodayMorningPresentation.target(for: card)
    }

    var body: some View {
        let title = TodayMorningPresentation.title(for: card)
        Group {
            if target == .none {
                face(title: title)
            } else {
                Button { onOpen(target) } label: { face(title: title) }
                    .hlPressable(hover: .lift)
                    .accessibilityHint(Text(verbatim: TodayMorningPresentation.accessibilityHint(for: card) ?? ""))
            }
        }
        .accessibilityActions {
            ForEach(Array(linkedLines.enumerated()), id: \.offset) { _, line in
                Button(line.text) { onOpen(TodayMorningPresentation.target(for: line)) }
            }
        }
        .accessibilityIdentifier("dashboard.morning.card.\(card.kind)")
    }

    /// The lines with a page of their own.
    private var linkedLines: [DailyMorning.Line] {
        card.lines.filter { TodayMorningPresentation.target(for: $0) != .none }
    }

    private func face(title: String) -> some View {
        HLCard {
            HLHomeCardStack(verbatim: title) { readRow }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // One element in the order the card reads; inside the button it is
        // the button's label.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: TodayMorningPresentation.accessibilityLabel(for: card)))
    }

    private var stacked: Bool {
        TodayLayout.stacksRead(dynamicTypeSize, isShortWindow: isShortWindow)
    }

    @ViewBuilder
    private var readRow: some View {
        let lines = TodayMorningPresentation.lines(for: card)
        let layout = TodayHeroReadLayout.resolve(
            hasScore: card.ring != nil,
            hasLeftContent: !lines.isEmpty || !card.sourceValues.isEmpty,
            stacked: stacked
        )
        switch layout {
        case .columnBesideRing:
            // Top-aligned, as the sentence's card: the first line stands at
            // the heading gap in every card.
            HStack(alignment: .top, spacing: HLLayout.cardGap) {
                column(lines)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ring
                    .frame(width: TodayHeroCard.ringColumnWidth)
            }
        case .columnAboveRing:
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                column(lines)
                ring
                    .frame(maxWidth: .infinity)
            }
        case .ringCentred:
            ring
                .frame(maxWidth: .infinity)
        case .columnFullWidth:
            column(lines)
        case .none:
            EmptyView()
        }
    }

    /// The server's lines, then each device score as a fact pair: the
    /// vendor's name over the value on its own scale.
    private func column(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: TodayHeroFacts.pairSpacing) {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: HLSpace.xxs) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        lineView(line)
                    }
                }
            }
            ForEach(Array(card.sourceValues.enumerated()), id: \.offset) { _, value in
                VStack(alignment: .leading, spacing: HLSpace.xxs) {
                    Text(verbatim: value.label)
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: TodayMorningPresentation.sourceValueText(value))
                        .hlText(.rowValue)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A line; one the server links to a value's page opens that page.
    @ViewBuilder
    private func lineView(_ text: String) -> some View {
        let line = card.lines.first { $0.text == text }
        let target = line.map(TodayMorningPresentation.target(for:)) ?? .none
        let label = Text(verbatim: text)
            .hlText(.prose)
            .fixedSize(horizontal: false, vertical: true)
        if target == .none {
            label
        } else {
            Button { onOpen(target) } label: { label }
                .hlPressable()
        }
    }

    @ViewBuilder
    private var ring: some View {
        if let ring = card.ring {
            // A score that rests on an earlier day shows the empty face, as
            // the Insights tile draws it: no number, no band.
            HLScoreRingLockup(
                fraction: TodayMorningPresentation.ringFraction(ring),
                value: TodayMorningPresentation.ringValueText(ring),
                tone: TodayMorningPresentation.ringTone(ring),
                diameter: TodayHeroCard.ringDiameter,
                accessibilityLabel: TodayMorningPresentation.ringAccessibilityLabel(for: card) ?? ""
            )
        }
    }
}
