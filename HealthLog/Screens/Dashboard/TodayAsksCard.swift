import SwiftUI

/// **The ask card at the top of Home** (server 1.50, #203, server PR
/// #1622): what today asks of the person, and no card at all when nothing
/// does.
///
/// It draws `DailyDigest.asks` as delivered and decides nothing: which rows
/// there are, their order and when a "later" holds is the server's policy.
/// One card, one row per ask, every row shown, spaced and never ruled.
///
/// **One line per ask** (concept K1, `docs/ui-standards.md` section 15). The
/// title over one line that says the state, on the card's reading edge
/// without a symbol (Alex, 28 Nov 2026), and at
/// the end of the same row two compact buttons (``TodayAskButtons``), every
/// button of every row the same fixed width. The title and the state
/// line stand on one line each. The state line is never cut; a title
/// shrinks a little and ends in "…" only as the last resort. A swipe on a
/// row does what its "Later" does; a consent row has no later and does not
/// swipe.
///
/// **The exception.** Where a state line does not fit beside the buttons (a
/// sentence instead of a few words, or the accessibility text sizes), the
/// whole card stacks in order: the title, the text in as many lines
/// as it needs, then the buttons. Nothing is cut to keep the row.
struct TodayAsksCard: View {
    let asks: [DailyAsk]
    /// The asks whose action is under way: their buttons wait.
    var pendingKeys: Set<String> = []
    /// What the card is for VoiceOver: today's asks, or a notice in the same
    /// form.
    var group: TodayAsksGroup = .asks
    let onAction: (DailyAsk, DailyPriorityItem.Action) -> Void

    @State private var width: CGFloat = 0
    /// The widest state line of the card, on one line.
    @State private var widestMeta: CGFloat = 0
    /// The pair's fixed button width at the reader's text size.
    @ScaledMetric(relativeTo: .caption) private var buttonWidth: CGFloat = HLCompactActionPair.buttonWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !asks.isEmpty {
            let ids = TodayAsksPresentation.ids(asks)
            let form = TodayAsksLayout.form(
                rowWidth: width - HLLayout.cardInset * 2,
                widestMeta: widestMeta,
                pairWidth: TodayAsksLayout.buttonsWidth(asks, buttonWidth: buttonWidth),
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )
            HLCard {
                VStack(alignment: .leading, spacing: TodayAsksLayout.rowSpacing(form)) {
                    ForEach(Array(zip(ids, asks)), id: \.0) { _, ask in
                        TodayAskRow(
                            ask: ask,
                            form: form,
                            isPending: pendingKeys.contains(ask.itemKey),
                            onAction: { onAction(ask, $0) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The card measures itself and its widest state line; neither
            // changes with the form chosen from them, so the measure cannot
            // feed back.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background {
                TodayAskMetaProbe(asks: asks)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widestMeta = $0 }
            }
            // The rows under one that left move up; under Reduce Motion
            // they only fade.
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3), value: ids)
            .accessibilityElement(children: .contain)
            .modifier(TodayAsksGroupName(group: group))
        }
    }
}

/// The two things that stand in the ask card's form. Only today's asks are
/// announced as "To do today"; a notice speaks with its own title.
enum TodayAsksGroup: Equatable {
    case asks
    case notice

    /// The name of the group, `nil` where the row's title says it all.
    var name: LocalizedStringKey? {
        self == .asks ? "daily.morning.toDo" : nil
    }

    var identifier: String {
        self == .asks ? "dashboard.asks" : "dashboard.notice"
    }
}

private struct TodayAsksGroupName: ViewModifier {
    let group: TodayAsksGroup

    func body(content: Content) -> some View {
        if let name = group.name {
            content
                .accessibilityLabel(Text(name))
                .accessibilityIdentifier(group.identifier)
        } else {
            content.accessibilityIdentifier(group.identifier)
        }
    }
}

/// How the rows of the ask card stand. Pure functions of measured widths,
/// so they are tested without a view.
enum TodayAsksLayout {
    enum Form: Equatable {
        /// Title over state line, the two buttons at the end.
        case oneLine
        /// The title, the text, the buttons, one under the other.
        case stacked
    }

    /// One line per ask where every state line of the card fits whole
    /// beside the buttons; else the whole card stacks, so its rows keep one
    /// shape. Always stacked at the accessibility sizes. Before anything is
    /// measured the card stands as it is meant to: on one line.
    static func form(
        rowWidth: CGFloat,
        widestMeta: CGFloat,
        pairWidth: CGFloat,
        isAccessibilitySize: Bool
    ) -> Form {
        if isAccessibilitySize { return .stacked }
        guard rowWidth > 0 else { return .oneLine }
        let room = HLAskRowBudget.textRoom(rowWidth: rowWidth, pairWidth: pairWidth)
        return ceil(widestMeta) <= room ? .oneLine : .stacked
    }

    /// The room the buttons take at the end of every row: the pair, or one
    /// button where no ask of the card has a second.
    static func buttonsWidth(_ asks: [DailyAsk], buttonWidth: CGFloat) -> CGFloat {
        HLCompactActionPair.pairWidth(buttonWidth: buttonWidth, hasSecondary: asks.contains { $0.secondaryAction != nil })
    }

    /// Room between two asks. There are no dividers; stacked rows are
    /// taller and stand further apart.
    static func rowSpacing(_ form: Form) -> CGFloat {
        form == .oneLine ? HLSpace.sm : HLLayout.cardGap
    }

    /// How far a title on one line may shrink before it ends in "…".
    static let titleMinimumScale: CGFloat = 0.85
}

/// What the ask card shows of an ask, decided without a view.
enum TodayAsksPresentation {
    /// Whether the ask is about safety (an overdue dose).
    static func isSafety(_ ask: DailyAsk) -> Bool {
        ask.tier == "safety"
    }

    /// The state line's ink: the warning colour for a safety ask, else the
    /// secondary ink of the row's meta line.
    static func metaStyle(_ ask: DailyAsk) -> AnyShapeStyle {
        isSafety(ask) ? AnyShapeStyle(HLColor.statusWarn) : AnyShapeStyle(HLColor.textSecondary)
    }

    /// One identity per row. The server's `itemKey` is unique; two rows that
    /// share one anyway still get two identities.
    static func ids(_ asks: [DailyAsk]) -> [String] {
        TodayMorningPresentation.uniqueIDs(asks.map(\.itemKey))
    }

    /// The short verb on a button (`daily.action.*`, worded as on the web).
    static func label(_ action: DailyPriorityItem.Action) -> String {
        TodayHeroCopy.actionLabel(action.labelKey)
    }

    /// The label of one of a row's actions. The offer of a blood pressure
    /// week is a consent and answers "Yes" and "No", whatever key the server
    /// words it with (#308).
    static func label(_ action: DailyPriorityItem.Action, of ask: DailyAsk) -> String {
        guard ask.kindToken == .bloodPressureWeekOffer else { return label(action) }
        return action == ask.primaryAction
            ? String(localized: "admin.pushRelay.question.yes")
            : String(localized: "admin.pushRelay.question.no")
    }

    /// The sign under a swiped row: a clock where it comes back later, else
    /// the one of putting a card away.
    static func swipeSymbol(_ action: DailyPriorityItem.Action) -> String {
        action.labelKey == "daily.action.later" ? "clock" : HLSwipeToDismiss.symbol
    }

    /// The line under the title: the state in a few words, worded on the
    /// server. Nothing of it is worded here.
    static func meta(_ ask: DailyAsk) -> String? {
        ask.body
    }

    /// A page of the server's web interface: the `href` as it is when it is
    /// a whole address, else under the server's own address.
    static func webURL(_ href: String, server: URL?) -> URL? {
        if let url = URL(string: href), url.scheme == "https" || url.scheme == "http" { return url }
        guard href.hasPrefix("/"), let server else { return nil }
        return URL(string: href, relativeTo: server)?.absoluteURL
    }

    /// The whole row for VoiceOver: the title, then the state.
    static func accessibilityLabel(_ ask: DailyAsk) -> String {
        [ask.title, meta(ask)].compactMap(\.self).joined(separator: ". ")
    }
}

/// Measures the widest state line of the card on one line without drawing
/// it.
private struct TodayAskMetaProbe: View {
    let asks: [DailyAsk]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(asks.enumerated()), id: \.offset) { _, ask in
                Text(verbatim: TodayAsksPresentation.meta(ask) ?? "")
                    .hlText(.rowSubtitle)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .hidden()
        .accessibilityHidden(true) // A measure, nothing to read.
    }
}

// MARK: - One row

struct TodayAskRow: View {
    let ask: DailyAsk
    let form: TodayAsksLayout.Form
    var isPending = false
    let onAction: (DailyPriorityItem.Action) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            switch form {
            case .oneLine:
                HStack(alignment: .center, spacing: 0) {
                    labels
                    Spacer(minLength: HLAskRowBudget.pairGap)
                    buttons(sharesWidth: false)
                }
            case .stacked where dynamicTypeSize.isAccessibilitySize:
                // In order: the title, the text, the two buttons.
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    title
                    meta
                    buttons(sharesWidth: true)
                }
            case .stacked:
                VStack(alignment: .trailing, spacing: HLSpace.xs) {
                    labels
                    buttons(sharesWidth: false)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: HLRowMetrics.minHeight, alignment: .leading)
        .contentShape(Rectangle())
        // A swipe does what "Later" does, for every row that has one. A
        // consent has none: it is answered, never put off.
        .hlSwipeActions(isEnabled: !isPending, leading: laterSwipe, trailing: laterSwipe)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard.asks.row.\(ask.kind)")
    }

    /// The swipe carries the word of the button it stands for ("Later", or
    /// "Not now" where the row does not come back).
    private var laterSwipe: HLSwipeAction? {
        TodayAskRoute.laterAction(of: ask).map { action in
            HLSwipeAction(
                Text(verbatim: TodayAsksPresentation.label(action)),
                systemImage: TodayAsksPresentation.swipeSymbol(action)
            ) { onAction(action) }
        }
    }

    /// The title over the state line. On one line each beside the buttons:
    /// the state line whole, the title a little smaller before it is cut.
    /// Stacked, both take the lines they need.
    private var labels: some View {
        let oneLine = form == .oneLine
        return VStack(alignment: .leading, spacing: HLRowMetrics.labelSpacing) {
            title
            meta
        }
        .frame(maxWidth: oneLine ? nil : .infinity, alignment: .leading)
        .layoutPriority(oneLine ? 1 : 0)
    }

    private var title: some View {
        let oneLine = form == .oneLine
        return Text(verbatim: ask.title)
            .hlText(.rowTitle)
            .lineLimit(oneLine ? 1 : nil)
            .minimumScaleFactor(oneLine ? TodayAsksLayout.titleMinimumScale : 1)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var meta: some View {
        let oneLine = form == .oneLine
        if let text = TodayAsksPresentation.meta(ask) {
            Text(verbatim: text)
                .hlText(.rowSubtitle)
                // A safety ask (an overdue dose) says its state in the
                // warning colour, as on the web (#203, 28 Nov 2026).
                .foregroundStyle(TodayAsksPresentation.metaStyle(ask))
                .lineLimit(oneLine ? 1 : nil)
                // Never at its own width: a long line on one line would push
                // the card past the page, the card would measure that width
                // and never learn that the line does not fit. The form
                // decides whether it does (``TodayAskMetaProbe``).
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dashboard.asks.meta")
        }
    }

    @ViewBuilder
    private func buttons(sharesWidth: Bool) -> some View {
        if let primary = ask.primaryAction {
            TodayAskButtons(
                primaryTitle: TodayAsksPresentation.label(primary, of: ask),
                secondaryTitle: ask.secondaryAction.map { TodayAsksPresentation.label($0, of: ask) },
                sharesWidth: sharesWidth,
                isPending: isPending,
                onPrimary: { onAction(primary) },
                onSecondary: { if let secondary = ask.secondaryAction { onAction(secondary) } }
            )
        }
    }
}

// MARK: - The buttons

/// **The two buttons of one ask**, and the one place their look is decided
/// (concept K1): the compact pair of ``HLCompactActionPair``, the grey
/// secondary action at the leading edge, the tinted main one at the trailing
/// edge, both the same fixed width. Every ask is a decision of its own, so every row
/// carries its own pair; none of them is filled solid, so the card stays
/// quieter than the page under it.
struct TodayAskButtons: View {
    let primaryTitle: String
    let secondaryTitle: String?
    /// The accessibility sizes: the two share the row as equal halves.
    var sharesWidth = false
    var isPending = false
    let onPrimary: () -> Void
    let onSecondary: () -> Void

    var body: some View {
        HLCompactActionPair(
            primaryTitle: primaryTitle,
            secondaryTitle: secondaryTitle,
            sharesWidth: sharesWidth,
            isPending: isPending,
            onPrimary: onPrimary,
            onSecondary: onSecondary
        )
    }
}
