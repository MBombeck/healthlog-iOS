import SwiftUI

/// The web-mirror Insights tab strip.
///
/// Mirrors the web `<InsightsTabStrip>` (`src/components/insights/insights-tab-
/// strip.tsx`): a horizontally-scrollable row of pills, the first always
/// **Übersicht** (the web `Overview` pill → `INSIGHTS_OVERVIEW_PATH`), the rest
/// per-metric. The strip is the navigation spine of the Insights tab — selecting
/// `Übersicht` shows the existing Insights overview body, selecting a metric pill
/// opens that metric's detail.
///
/// **Order + visibility** come from `InsightsLayoutStore` (the server-synced
/// `/api/insights/layout` order/visibility the operator already curates), so the
/// strip order tracks the tile order the operator set — one source of truth, no
/// second layout vocabulary. **Availability** is gated on `MeasurementsStore`
/// (mirror web `:290-306` "≥1 observation in the window"): a metric pill renders
/// ONLY when the operator has data for that kind AND the layout has it visible.
/// No availability → only the Übersicht pill, exactly like web. As data lands a
/// pill "lights up" — there are never dead pills.
///
/// **Look:** monochrome (Doctrine — colour is signal only). The selected pill is
/// a filled `HLText.primary` capsule with inverted label; unselected pills are
/// quiet outlined capsules. ONE glass surface budget is respected: the strip
/// itself carries no glass (the nav scroll-edge owns the Insights header glass);
/// pills are flat fills, never glass on content.
struct InsightsMetricTabStrip: View {
    /// The current selection (`.overview` or `.metric(kind)`), owned by the host
    /// container so the content area can switch off the same value.
    @Binding var selection: InsightsTabSelection

    /// The pill to show chosen when it is not the selection: the page a
    /// swipe is passing (``InsightsPagerModel/stripSelection``). A tap still
    /// writes `selection`.
    var shownSelection: InsightsTabSelection?

    /// The FROZEN ordered selection list shared verbatim with the
    /// container's swipe pager (`InsightsContainerScreen.pagerOrder`). The strip
    /// renders pills from EXACTLY this list (only folding grouped metrics into
    /// category pills), so the highlighted pill and the visible page can never
    /// drift — and, critically, the strip's pill order is anchor-stable for the
    /// same reason the pager is: it does not re-derive a possibly-grown order from
    /// raw availability. Replaces the prior `layout` + availability inputs.
    let orderedSelections: [InsightsTabSelection]

    /// Q-insights-scroll — fired on EVERY pill tap (including a re-tap of the
    /// ALREADY-selected pill). A plain `selection = sel` write is a no-op when the
    /// value is unchanged, so it can never carry the "re-tap the active page"
    /// intent; the container needs an explicit per-tap signal to drive the
    /// animated scroll-to-top of the active page. Defaults to a no-op so existing
    /// previews compile unchanged. The swipe path never calls this (it moves
    /// `selection` via the pager), so only a deliberate pill tap animates a reset.
    var onPillTap: (InsightsTabSelection) -> Void = { _ in }

    /// Tapped the trailing "customise" affordance at the strip's end.
    /// Opens the strip-customise sheet (reorder + show/hide metric tabs). The
    /// affordance only renders when this is wired (defaults to a no-op so the
    /// existing previews + any non-customisable embed compile unchanged AND the
    /// trailing pencil is absent there). Subtle + monochrome, mirroring the
    /// quiet outlined pill treatment.
    var onCustomize: (() -> Void)?

    /// **22-01 (R4) / 22-02 — the honest note about a strip that knows nothing,
    /// carried INSIDE the strip's own row.**
    ///
    /// `nil` in every ordinary state, and in every embed that does not pass one,
    /// so this file's composition is unchanged when there is nothing to say.
    ///
    /// It lives here rather than under the strip because 22-02's accessibility
    /// gate measured what a line of prose costs in PINNED chrome: at
    /// AccessibilityXXXL an unbounded caption below the divider took 217pt of an
    /// 874pt screen and the Insights score grid stopped materialising behind it;
    /// bounded to two lines it still took 113pt and cost a score card. The strip
    /// already reserves a row whose height the pills set, and the note is
    /// single-line and no taller than a pill — so it displaces nothing, and the
    /// horizontal room it uses is room the short strip was not using anyway.
    var availabilityNote: String?
    /// The measure the HRV page shows: its pill and menu entry name that one
    /// (SDNN and RMSSD carry different names, #204).
    var hrvShownAs: MetricKind = .hrv

    /// `true` while the strip belongs to the pager's visible page. A strip
    /// that becomes visible stands at the selected chip again, whatever it
    /// showed while its page was out of view.
    var isOnVisiblePage = true
    /// Extra room before the first pill and after the last, where the strip
    /// runs past the page's column to the edges of a wide window: the first
    /// pill still starts on the column's edge.
    var edgeInset: CGFloat = 0

    /// Where the pager stands, for the indicator that travels with it;
    /// `nil` (a preview, an embed without a pager) rests it on the selection.
    var indicator: InsightsStripIndicatorModel?

    /// Gates the strip's own slide to a pill out of view: with Reduce Motion
    /// the strip jumps there instead.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    /// The strip's visible width, so no single pill outgrows the screen at
    /// the largest text sizes.
    @State var stripWidth: CGFloat = 0
    /// Which ends of the strip are cut right now; only those fade.
    @State private var cutLeading = false
    @State private var cutTrailing = true
    /// The strip's own scroll position, moved only when the chosen pill
    /// would otherwise stand out of view.
    @State private var position = ScrollPosition(edge: .leading)
    /// Offset, width and pill frames as last seen. Not observed: the strip
    /// asks it when the selection moves and is never run by it.
    @State private var scrollState = InsightsStripScrollState()

    /// The coordinate space of the strip's content, in which the pills'
    /// frames are measured.
    private nonisolated static let contentSpace = "insights.tabStrip.content"

    /// The pill drawn as chosen, and the one the strip keeps in view.
    private var shown: InsightsTabSelection {
        shownSelection ?? selection
    }

    var body: some View {
        let entries = stripEntries
        // A single horizontal row: Übersicht · flat metrics · category MENU
        // pills (tap → native selection menu of the category's members) ·
        // special pages. Picking a menu member drives the pager via
        // `selectPill`; the contiguous swipe order is owned by the pager and
        // untouched here.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HLSpace.sm) {
                ForEach(Array(entries.enumerated()), id: \.element) { index, entry in
                    stripPill(for: entry)
                        .anchorPreference(key: InsightsPillFrameKey.self, value: .bounds) { [index: $0] }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { frame in
                            scrollState.frames[index] = frame
                        }
                }
                if let onCustomize {
                    customizePill(action: onCustomize)
                }
                if let availabilityNote {
                    Text(availabilityNote)
                        .hlText(.factLabel)
                        // Single line by construction: this rides the pills'
                        // row and may never be the thing that makes it taller.
                        .lineLimit(1)
                        .padding(.horizontal, HLSpace.md)
                        .padding(.vertical, HLSpace.sm)
                }
            }
            .padding(.horizontal, HLLayout.pageMargin + edgeInset)
            .padding(.vertical, HLSpace.sm)
            // The one filled capsule, over the pills and under no finger: it
            // travels with the pager, and only it is drawn while it does.
            .overlayPreferenceValue(InsightsPillFrameKey.self) { anchors in
                GeometryReader { proxy in
                    InsightsStripIndicator(
                        frames: anchors.mapValues { proxy[$0] },
                        labels: entries.map { indicatorLabel($0) },
                        entryIndexByPage: InsightsStripGeometry.entryIndexByPage(
                            order: orderedSelections,
                            entries: entries
                        ),
                        selectedPage: orderedSelections.firstIndex(of: shown) ?? 0,
                        stripWidth: stripWidth,
                        model: indicator
                    )
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .coordinateSpace(.named(Self.contentSpace))
        }
        .scrollPosition($position)
        .scrollClipDisabled()
        // The strip fades out where a chip runs out of view, so it reads
        // as "more this way" instead of a cut piece ("⌄" alone at the
        // edge looked like a control). An end at rest stays sharp.
        .onScrollGeometryChange(for: [CGFloat].self) { geometry in
            [geometry.contentOffset.x, geometry.containerSize.width, geometry.contentSize.width]
        } action: { _, values in
            scrollState.offset = values[0]
            scrollState.viewport = values[1]
            scrollState.content = values[2]
            let ends = HLEdgeFade.cutEnds(offset: values[0], visible: values[1], content: values[2])
            if ends.leading != cutLeading { cutLeading = ends.leading }
            if ends.trailing != cutTrailing { cutTrailing = ends.trailing }
        }
        .hlEdgeFade(
            length: InsightsStripLayout.fadeLength(contentInset: HLLayout.pageMargin + edgeInset),
            leading: cutLeading,
            trailing: cutTrailing
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
        // The strip stays where it is. It moves only when the chosen pill
        // would stand out of view (a swipe to a page whose pill is off the
        // edge, a deep link), and then only as far as that pill and a peek of
        // its neighbour need: no slide to the middle on every page change.
        .task {
            // A strip built on a page far along (a deep link) starts with
            // its pill in view, without animation, once the pills are laid out.
            await Task.yield()
            keepChosenPillInView(entries: entries, animated: false)
        }
        .onChange(of: shown) { _, _ in
            keepChosenPillInView(
                entries: stripEntries,
                animated: Self.slidesToSelection(isOnVisiblePage: isOnVisiblePage, reduceMotion: reduceMotion)
            )
        }
        // W22-audit Finding #6 — expose the strip as one container of pills so
        // VoiceOver groups them as a navigable set (the iOS-idiomatic stand-in
        // for the web tablist role). The pills keep their `.isSelected`/`.isButton`
        // traits; `.contain` just gives the group a single accessible boundary.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("insights.tabStrip")
    }

    /// Scrolls the strip just far enough that the chosen pill stands in view
    /// (``InsightsStripGeometry/offsetToShow(pillMinX:pillMaxX:offset:viewport:content:peek:)``);
    /// does nothing when it already does.
    private func keepChosenPillInView(entries: [InsightsStripEntry], animated: Bool) {
        let anchor = Self.scrollAnchor(forSelection: shown, in: entries)
        guard let index = entries.firstIndex(where: { Self.scrollAnchor(for: $0) == anchor }),
              let frame = scrollState.frames[index],
              let target = InsightsStripGeometry.offsetToShow(
                  pillMinX: frame.minX,
                  pillMaxX: frame.maxX,
                  offset: scrollState.offset,
                  viewport: scrollState.viewport,
                  content: scrollState.content
              ) else { return }
        if animated {
            withAnimation(.snappy(duration: 0.25)) { position.scrollTo(x: target) }
        } else {
            position.scrollTo(x: target)
        }
    }

    /// The words the indicator draws over a pill it covers: the pill's own.
    private func indicatorLabel(_ entry: InsightsStripEntry) -> InsightsStripIndicator.Label {
        switch entry {
        case .overview:
            .init(title: InsightsTabSelection.overview.pillTitle, showsChevron: false)
        case let .flat(kind):
            .init(title: InsightsTabSelection.metric(kind).naming(hrvShownAs: hrvShownAs).pillTitle, showsChevron: false)
        case let .special(page):
            .init(title: InsightsTabSelection.special(page).pillTitle, showsChevron: false)
        case let .group(category, members):
            .init(
                title: Self.categoryPillTitle(category, selection: shown, members: members, hrvShownAs: hrvShownAs),
                showsChevron: true
            )
        }
    }

    /// Q-insights-scroll — the single entry point for a pill tap. Always reports
    /// the tap up via `onPillTap` (so a re-tap of the active page can animate it
    /// to the top), THEN sets `selection`. The order matters: `onPillTap` fires
    /// even when the value is unchanged (a re-tap), whereas the `selection` write
    /// no-ops in that case. A first-time selection both reports AND switches.
    private func selectPill(_ sel: InsightsTabSelection) {
        onPillTap(sel)
        selection = sel
    }

    /// Whether the strip slides to a pill out of view: only the strip in
    /// view, and only with motion allowed; otherwise it jumps there.
    nonisolated static func slidesToSelection(isOnVisiblePage: Bool, reduceMotion: Bool) -> Bool {
        isOnVisiblePage && !reduceMotion
    }

    /// The strip render model: Übersicht + flat pills + category
    /// pills, derived from `orderedSelections`. The swipe order (the flat pager)
    /// stays the flat `orderedSelections`; this only changes which PILLS render
    /// (a multi-member category folds to one category pill).
    private var stripEntries: [InsightsStripEntry] {
        InsightsStripEntry.strip(from: orderedSelections)
    }

    /// Renders one strip entry: Übersicht / a flat metric pill / a special pill /
    /// a category pill (a native selection `Menu` over the category's members).
    @ViewBuilder
    private func stripPill(for entry: InsightsStripEntry) -> some View {
        switch entry {
        case .overview:
            let sel = InsightsTabSelection.overview
            pill(
                title: sel.pillTitle,
                accessibilityTitle: sel.title,
                isSelected: shown == sel,
                identifier: sel.tabStripPillIdentifier
            ) { selectPill(sel) }
        case let .flat(kind):
            let sel = InsightsTabSelection.metric(kind)
            let named = sel.naming(hrvShownAs: hrvShownAs)
            pill(
                title: named.pillTitle,
                accessibilityTitle: named.title,
                isSelected: shown == sel,
                identifier: sel.tabStripPillIdentifier
            ) { selectPill(sel) }
        case let .special(page):
            let sel = InsightsTabSelection.special(page)
            pill(
                title: sel.pillTitle,
                accessibilityTitle: sel.title,
                isSelected: shown == sel,
                identifier: sel.tabStripPillIdentifier
            ) { selectPill(sel) }
        case let .group(category, members):
            categoryPill(category, members: members)
        }
    }

    /// A category parent pill — a native SwiftUI `Menu` (monochrome, glass-free,
    /// VoiceOver- and reduce-motion-correct for free). Its label is the category
    /// name + a trailing `chevron.down`; its items are the available member
    /// metrics in flat-swipe order. Tapping an item calls `selectPill`, which
    /// drives the pager to that member's page (same jump a flat pill performs) —
    /// the operator's loved contiguous swipe stays entirely on the pager and is
    /// untouched. The native menu replaces the rejected v0153 downward accordion.
    ///
    /// The pill carries the SELECTED treatment when the current `selection` is one
    /// of this category's members (web `isGroupActive`), so the operator always
    /// sees which category the visible page lives in. A `.group` strip entry has
    /// ≥2 members (a 1-member category folds to `.flat` upstream), so there is
    /// never a one-item menu — single-member categories render as plain pills.
    @ViewBuilder
    private func categoryPill(
        _ category: InsightsMetricCategory,
        members: [InsightsTabSelection]
    ) -> some View {
        if !members.isEmpty {
            let isActive = isCategoryActive(category)
            Menu {
                ForEach(members, id: \.self) { member in
                    Button {
                        selectPill(member)
                    } label: {
                        let named = member.naming(hrvShownAs: hrvShownAs)
                        if shown == member {
                            Label(named.title, systemImage: "checkmark")
                        } else {
                            Text(named.title)
                        }
                    }
                }
            } label: {
                InsightsPillLabel(
                    title: Self.categoryPillTitle(category, selection: shown, members: members, hrvShownAs: hrvShownAs),
                    showsChevron: true,
                    stripWidth: stripWidth,
                    color: HLText.secondary
                )
                // The pill at rest, as every pill of the strip.
                .padding(.horizontal, HLSpace.md)
                .padding(.vertical, HLSpace.sm)
                .background {
                    Capsule(style: .continuous).fill(HLSurface.tertiary)
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(HLText.tertiary.opacity(0.35), lineWidth: 1)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.hlRow)
            .sensoryFeedback(.selection, trigger: isActive) { _, active in active && isOnVisiblePage }
            .accessibilityIdentifier(category.tabStripPillIdentifier)
            .accessibilityLabel(Self.categoryPillAccessibilityLabel(
                category, selection: shown, members: members, hrvShownAs: hrvShownAs
            ))
            // A Menu already exposes its button/menu role to VoiceOver; carry the
            // selected treatment through as a trait so the active category reads as
            // selected, mirroring the flat pills.
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        }
    }

    /// The title of a category pill: always the category's name, as on the
    /// web (Alex, 29 Nov 2026). The page's own title names the value shown;
    /// the pill says where it lives and is filled while one of its pages is
    /// shown, so "Tagesbelastung" never stands twice, as title and as pill.
    static func categoryPillTitle(
        _ category: InsightsMetricCategory,
        selection _: InsightsTabSelection,
        members _: [InsightsTabSelection],
        hrvShownAs _: MetricKind = .hrv
    ) -> String {
        category.label
    }

    /// VoiceOver hears the category and, while one of its pages is shown, that page.
    static func categoryPillAccessibilityLabel(
        _ category: InsightsMetricCategory,
        selection: InsightsTabSelection,
        members: [InsightsTabSelection],
        hrvShownAs: MetricKind = .hrv
    ) -> String {
        members.contains(selection)
            ? "\(category.label), \(selection.naming(hrvShownAs: hrvShownAs).title)" : category.label
    }

    /// True when the current selection belongs to `category` — drives the category
    /// pill's active treatment + scroll-into-view anchoring. Resolved
    /// over the whole selection, so the Aktivität pill also lights up on the
    /// `workouts` special page now that it is one of that category's members.
    private func isCategoryActive(_ category: InsightsMetricCategory) -> Bool {
        InsightsCategoryGroups.category(for: shown) == category
    }

    /// The scroll anchor `id` for a rendered strip entry. A flat pill anchors on
    /// its own `InsightsTabSelection`; a category pill anchors on a stable
    /// per-category token so a member-page selection can scroll the PARENT pill
    /// into view (the member itself has no pill of its own).
    nonisolated static func scrollAnchor(for entry: InsightsStripEntry) -> InsightsStripAnchor {
        switch entry {
        case .overview: .selection(.overview)
        case let .flat(kind): .selection(.metric(kind))
        case let .special(page): .selection(.special(page))
        case let .group(category, _): .category(category)
        }
    }

    /// The scroll anchor matching the CURRENT selection, resolved against the
    /// pills the strip actually renders: a member of a folded category pill
    /// resolves to that pill's anchor, everything else to its own pill. A
    /// category with one member renders that member as a plain pill, so its
    /// anchor is the member's own, not the category's.
    nonisolated static func scrollAnchor(
        forSelection selection: InsightsTabSelection,
        in entries: [InsightsStripEntry]
    ) -> InsightsStripAnchor {
        for entry in entries {
            if case let .group(category, members) = entry, members.contains(selection) {
                return .category(category)
            }
        }
        return .selection(selection)
    }
}

// MARK: - Selection model

/// The three **special** Insights pages (web `/insights/mood`,
/// `/insights/medications`, `/insights/workouts`). Unlike a metric page these are
/// composite surfaces driven by `MoodStore` / `MedicationsStore` / `WorkoutsStore`
/// (mood = score + stability + patterns; medications = per-med adherence; workouts
/// = recent-workout list), so they have no single chartable `MetricKind`. They map
/// to their own layout slugs (`mood` / `medications` / `workouts`), already part of
/// `InsightsLayoutTileId.serverKnownIds`, so the server layout order curates their
/// strip position alongside the metric pills.
enum InsightsSpecialPage: String, Hashable, CaseIterable {
    case mood
    case medications
    case workouts
    /// The ECG recording surface (web `/insights/ecg`,
    /// server v1.28.50). Composite like its siblings: ECG has no
    /// `MeasurementType` and therefore no chartable `MetricKind`, so it is a
    /// page driven by `EcgStore` rather than a metric pill. **Data-gated on
    /// `EcgStore.hasRecordings`** — an account with no recordings sees no pill
    /// at all, exactly as the web gates it (`insights-tab-strip.tsx:588`).
    case ecg

    /// The English-canonical `InsightsLayoutTileId` slug this page maps to.
    var slug: String {
        switch self {
        case .mood: InsightsLayoutTileId.mood
        case .medications: InsightsLayoutTileId.medications
        case .workouts: InsightsLayoutTileId.workouts
        case .ecg: InsightsLayoutTileId.ecg
        }
    }

    /// The special page for a layout slug, or `nil` for any non-special slug.
    static func page(forSlug slug: String) -> InsightsSpecialPage? {
        let normalized = InsightsLayoutTileId.normalize(slug)
        return allCases.first { $0.slug == normalized }
    }

    /// The server feature-module this special page belongs to, or `nil` for
    /// a core / never-gated page. When the owning module is OFF the page is
    /// dropped from the strip + pager.
    ///
    /// `medications` used to return `nil` here on the (then-true)
    /// assumption that it was CORE. The server made it a real toggle (registry
    /// D3 / web v1.18.1), so the page now gates like its siblings — otherwise a
    /// user who switched Medications off still saw its Insights page.
    var moduleKey: ModuleKey? {
        switch self {
        case .mood: .mood
        case .workouts: .workouts
        case .medications: .medications
        // Server v1.39 — `GET/POST /api/insights/ecg` and `ecg/[id]` carry no AI
        // gate and no module gate: a recording is device data. The `insights`
        // module means "AI analysis" only (migration 0343 switched it off for
        // every "Hide Coach" account), so the ECG page is gated on its data
        // (`EcgStore.hasRecordings`) alone.
        case .ecg: nil
        }
    }

    /// Whether this page's owning module is on. `true` for a page without an
    /// owning module and when no gate is wired / the map is absent.
    @MainActor
    func isModuleEnabled(in gate: ModuleGate?) -> Bool {
        guard let key = moduleKey, let gate else { return true }
        return gate.isEnabled(key)
    }

    /// The localized pill / page title (reuses the existing web-parity nav keys).
    var title: String {
        switch self {
        case .mood: String(localized: "Mood")
        case .medications: String(localized: "Medications")
        case .workouts: String(localized: "Workouts")
        case .ecg: String(localized: "insights.ecg.title")
        }
    }
}

/// What the Insights tab strip currently has selected — the Übersicht surface,
/// one metric's detail, or one of the three special composite pages. Drives both
/// the strip's selected-pill treatment and the container's content switch.
enum InsightsTabSelection: Hashable {
    case overview
    case metric(MetricKind)
    /// A composite special page (mood / medications / workouts).
    case special(InsightsSpecialPage)

    /// The localized pill / page title.
    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case let .metric(kind): kind.displayName
        case let .special(page): page.title
        }
    }

    /// The title on the strip's pill: the page title, shortened where the
    /// full name would take half the strip ("Sauerstoffsättigung"), else the
    /// metric's shared short form. VoiceOver reads ``title``.
    var pillTitle: String {
        switch self {
        case .metric(.spo2): String(localized: "insights.tabStrip.pill.spo2")
        case let .metric(kind): kind.shortDisplayName
        default: title
        }
    }

    /// The selection whose name a pill shows: the HRV slot names the measure
    /// its page shows (SDNN or RMSSD), every other slot itself.
    func naming(hrvShownAs: MetricKind) -> InsightsTabSelection {
        self == .metric(.hrv) ? .metric(hrvShownAs) : self
    }

    /// Stable UI-test identifier for the strip pill.
    var tabStripPillIdentifier: String {
        switch self {
        case .overview: "insights.tabStrip.pill.overview"
        case let .metric(kind): "insights.tabStrip.pill.\(kind.rawValue)"
        case let .special(page): "insights.tabStrip.pill.\(page.rawValue)"
        }
    }

    /// The full ordered tab list — Übersicht first, then the availability-gated
    /// metric AND special selections in the server layout order. The SINGLE
    /// source of truth shared by the tab strip (pill order) and the container's
    /// swipe pager (page order), so the highlighted pill and the visible page stay
    /// in lockstep.
    ///
    /// The three special slugs (`mood` / `medications` / `workouts`) now
    /// resolve to a `.special` page when the operator HAS data for them
    /// (`availableSpecials`), placed at their server-layout slot exactly like a
    /// metric pill. A special with no data is skipped (Doctrine: never a dead
    /// pill — the surface self-suppresses rather than showing an empty box).
    ///
    /// The recovery family is the one exception: its pages are a FIXED
    /// block right after Übersicht (see below), and the returned order is
    /// otherwise the operator's curated layout order verbatim, with no
    /// category re-sort and no appends.
    ///
    /// - Parameter recoveryKinds: the recovery family members with a current
    ///   reading, in the family's order; each becomes a metric page under the
    ///   Recovery pill. Empty when the module is off or nothing is current.
    static func ordered(
        layout: InsightsLayout,
        availableKinds: Set<MetricKind>,
        availableSpecials: Set<InsightsSpecialPage> = [],
        recoveryKinds: [MetricKind] = []
    ) -> [InsightsTabSelection] {
        var entries: [InsightsTabSelection] = [.overview]
        var placedSpecials: Set<InsightsSpecialPage> = []
        // Recovery stands right after Übersicht, where the web pushes its
        // hard-coded recovery entry (`insights-tab-strip.tsx:534-547`). The
        // members carry no layout slug, so the layout loop below never places
        // them a second time, and the strip folds them into one pill as it
        // folds Heart.
        var placedRecovery: Set<MetricKind> = []
        for kind in recoveryKinds where InsightsCategoryGroups.recoveryKinds.contains(kind) {
            guard placedRecovery.insert(kind).inserted else { continue }
            entries.append(.metric(kind))
        }
        for tile in layout.visibleTiles {
            if let kind = InsightsTabSlug.metricKind(forSlug: tile.id) {
                guard availableKinds.contains(kind) else { continue }
                entries.append(.metric(kind))
            } else if let page = InsightsSpecialPage.page(forSlug: tile.id) {
                guard availableSpecials.contains(page),
                      !placedSpecials.contains(page) else { continue }
                entries.append(.special(page))
                placedSpecials.insert(page)
            }
        }
        // P8 (v0141 parity) — ECG is NOT a server layout tile (see
        // `InsightsLayoutTileId.ecg`), so it can never arrive through
        // `visibleTiles`. It is appended here, AFTER the layout order, and the
        // category fold below then pulls it into the Heart block at that
        // category's first slot — which is exactly what the web does: the ECG
        // entry is injected into the Heart group's popover rather than ordered
        // as a metric (`insights-tab-strip.tsx:176-181, 588`). With no heart
        // metric available at all it stays at the tail as its own Heart pill
        // (web `:614` emits the group for ECG alone in the same case).
        // `availableSpecials` carries `.ecg` only when the operator HAS
        // recordings — the whole gate (no module gate since server v1.39).
        if availableSpecials.contains(.ecg), !placedSpecials.contains(.ecg) {
            entries.append(.special(.ecg))
            placedSpecials.insert(.ecg)
        }
        // The `recovery` and `steps` tail-appends are both
        // GONE. Recovery is now placed as the fixed block above (web
        // parity); `steps` is a first-class server layout slug (it entered
        // `SUB_PAGE_METRIC` in web v1.12 and the server's resolver auto-merges it
        // onto older saved layouts), so it arrives through `visibleTiles` at its
        // curated position like every other metric.
        //
        // v0153 restored (`c8f1aa3b` reverted it → the swipe-order regression came
        // back): make the order CATEGORY-CONTIGUOUS as the LAST step. This is the
        // single production entry point from which the live list, the frozen
        // `pagerOrder`, the strip fold, and the pager pages all derive, so folding
        // here (and ONLY here) keeps them in lockstep — pill N ↔ page N, one swipe
        // = one step. It is NOT a re-sort of the server layout: the strip folds each
        // category to ONE pill at its first member's slot regardless, so the Web-
        // paritätische Pill-Slots stay identical (no PUT, no server write) — only
        // the iOS swipe TRAVERSAL (which the web has no equivalent of) becomes
        // block-contiguous. Do NOT remove this again as "non-parity": the raw layout
        // order scatters a category's members (e.g. vitals' oxygen/active-energy/
        // resting-pulse between Gewicht/BMI/Schlaf), so a swipe through "Vitalwerte"
        // jumps ~3 pills out then back. The invariant + monotone-walk tests guard it.
        return categoryContiguous(entries)
    }

    /// v0153 restored + Parity 4.4 widened — a PURE reorder of an ordered selection
    /// list that pulls every category's members to sit immediately after that
    /// category's FIRST member, while leaving Übersicht, flat (ungrouped) metrics,
    /// and ungrouped/pinned special pages at their original slots. The category
    /// SEQUENCE is preserved (anchored on each category's first appearance in the
    /// input, i.e. the operator's curated order between categories) — only the
    /// *interleaving* is removed.
    ///
    /// Widened vs. the original v0153 pass (which clustered only `.metric`): members
    /// are whole `InsightsTabSelection`s keyed via
    /// `InsightsCategoryGroups.category(for:)`, so a grouped special page
    /// (`.special(.workouts)` → Aktivität, a member since Parity 4.4) clusters into
    /// its category block alongside the chartable activity metrics — mirroring the
    /// strip fold, which groups by the very same lookup. `.overview`, pinned/flat
    /// metrics, and mood/medications (category == nil) keep their slots verbatim.
    ///
    /// Deterministic + idempotent: running it again yields the same list (members
    /// are already contiguous after the first pass). `nonisolated static` so the
    /// unit tests can drive it without a view.
    nonisolated static func categoryContiguous(
        _ entries: [InsightsTabSelection]
    ) -> [InsightsTabSelection] {
        // Members per category, in first-seen (flat-swipe) order.
        var membersByCategory: [InsightsMetricCategory: [InsightsTabSelection]] = [:]
        for selection in entries {
            if let category = InsightsCategoryGroups.category(for: selection) {
                membersByCategory[category, default: []].append(selection)
            }
        }
        var result: [InsightsTabSelection] = []
        var emittedCategories: Set<InsightsMetricCategory> = []
        for entry in entries {
            guard let category = InsightsCategoryGroups.category(for: entry) else {
                // Übersicht / flat metric / pinned-or-ungrouped special — keep its
                // slot verbatim.
                result.append(entry)
                continue
            }
            // A grouped member: emit the WHOLE category's members the first time we
            // reach any of them (at this first member's slot), then skip the later
            // scattered members entirely (they were just pulled forward here).
            guard !emittedCategories.contains(category) else { continue }
            emittedCategories.insert(category)
            result.append(contentsOf: membersByCategory[category] ?? [])
        }
        return result
    }
}

// MARK: - Slug ↔ MetricKind table

/// The EN-canonical Insights layout slug ↔ `MetricKind` mapping (mirror of the
/// web `SUB_PAGE_METRIC` table, `insights-tab-strip.tsx:114-246`). The slug
/// vocabulary is the same English-canonical set `InsightsLayoutTileId` already
/// owns (`blood-pressure`, `pulse`, `weight`, …); this maps the chartable subset
/// onto the iOS `MetricKind` enum so the strip can build a per-metric pill from
/// the server layout order.
///
/// Widened to the full chartable metric universe the server's
/// layout enum now accepts (`v0.11-server-to-ios-insights-layout-enum-
/// WIDENED.md`). Every slug below maps to a `MetricKind` that already exists in
/// the enum and already carries assessment wiring; the strip still gates
/// each pill on ≥1 measurement, so adding ids never produces a dead pill.
///
/// Slugs WITHOUT a single chartable `MetricKind` are intentionally absent:
/// - `overview` — the Übersicht pill, not a metric.
/// - `workouts` — a workout list, no single metric series.
/// - `mood` — two half-metrics (score / stability), no single chart kind.
/// - `medications` — adherence, not a measurement series.
/// - `audio-events` — no chartable `MetricKind` (`audioExposureEvent` is a
///   HealthKit CATEGORY / event-marker type, not a continuous quantity series;
///   forcing it into the chartable model would be wrong — see W28d report. If
///   ever surfaced it belongs as an event-COUNT, not a line chart).
///
/// `walking-steadiness` DOES map now: `appleWalkingSteadiness` is a clean
/// 0–100 % mobility quantity, wired into the HK registry + `slugToKind` below.
///
/// These render no metric pill (web shows them as group/flat non-chart entries);
/// every pill that renders routes to a working `ChartDetailScreen`, so there are
/// no dead pills.
enum InsightsTabSlug {
    /// The chartable `MetricKind` for a layout slug, or `nil` for non-chart slugs
    /// (`overview`, `workouts`, `mood`, `medications`, or any unknown id).
    ///
    /// The canonical slug ⇄ kind table now lives on
    /// the plattform-free `InsightsLayoutTileId` (compiled into the widget
    /// extension too) so the `LatestMeasurement` widget can build a per-metric
    /// deep link. This app-only wrapper delegates to it (normalising legacy
    /// German aliases first), keeping every existing call site unchanged.
    static func metricKind(forSlug slug: String) -> MetricKind? {
        InsightsLayoutTileId.kind(forSlug: slug)
    }

    /// The layout slug for a chartable `MetricKind` (reverse of
    /// `slugToKind`), or `nil` for a kind with no Insights slug. Used by the
    /// Dashboard tile tap to feed the `AppRouter.selectInsightsMetric(_:)` deep
    /// link so a tap lands the operator IN the Insights tab on that metric's
    /// page (instead of pushing a duplicate-feeling detail onto the Home stack).
    static func slug(forKind kind: MetricKind) -> String? {
        InsightsLayoutTileId.slug(forKind: kind)
    }

    /// Every chartable layout slug (the `slugToKind` key set). Used by
    /// `InsightsCategoryGroups` to build the reverse kind→slug map for category
    /// resolution. Order is unspecified (the strip orders by layout, not this).
    static var allChartableSlugs: [String] {
        Array(InsightsLayoutTileId.slugToKind.keys)
    }
}
