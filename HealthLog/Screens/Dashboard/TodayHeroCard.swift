import SwiftUI

/// **Web-parity `TodayHero` — the promoted day's read at the top of the
/// dashboard.** A faithful SwiftUI port of `src/components/daily/today-hero.tsx`
/// (reworked in web v1.29.1: the multi-ring cluster was stripped, leaving a
/// single health ring). Backed by ``DailyDigestStore`` over `GET /api/daily/digest`.
///
/// iOS **renders the digest verbatim** — it recomputes no score / band / delta,
/// warms no AI on mount, and invents no colour: the ring is fully monochrome
/// (Wave 2 dropped the band-derived cap dot), and each
/// hint's status shows only on its symbol. Composition, top → bottom:
///   1. the **heading** — the lead sentence (`lead.text`, else
///      `briefingLead ?? line`) FULL WIDTH,
///      never squeezed by a trailing sibling (operator b227: "Überschrift gehört
///      über den Wert, nicht daneben");
///   2. one row: on the left three or four equal fact pairs; on the right
///      the health-score ring lockup with its footnotes (steady weeks, Rest
///      Mode), rendered ONLY when the digest carries a score (25-02 /
///      E-2026-08-29 #2). The lead already says what the muted signal line
///      said, so the hero no longer shows it. The layout is
///      ``TodayHeroReadLayout``; the ring opens the health score's page,
///      the sentence the daily briefing;
///   3. UNDER the card, as a section of its own, the bounded 0–3 "worth a
///      look" hints (``TodayHeroWorthALookSection``), one slim card each.
///
/// **Wave 2 (b227 operator walkthrough) removals:** the "read the full briefing"
/// button (the ring tap already opens the same Insights overview) and the
/// "-X gegenüber Ausgangswert" delta chip are gone, as is the hero parallax.
struct TodayHeroHost: View {
    /// Home-local front door for the `checkup.view` intent — the FALLBACK only:
    /// pushes the Vorsorge reminders manage surface via the dashboard's
    /// `showVorsorge` state when the due reminder has no capture flow.
    let onOpenVorsorge: () -> Void
    /// Opens the bottom "Anstehende Einnahmen" slide-up sheet
    /// (`AnstehendeEinnahmenSheet`, the dashboard's `showIntakesSheet` state).
    /// The `dose.log` intent routes HERE instead of the medication detail screen:
    /// the sheet is the one-tap "Dosis erfassen" surface (operator b227).
    let onShowIntakes: () -> Void
    /// The window is short (``TodayLayout/isShortWindow(height:width:)``): the hero
    /// keeps to its short-window height.
    var isShortWindow = false

    @Environment(DailyDigestStore.self) private var store
    @Environment(AppRouter.self) private var router
    /// Read ONLY inside `handleAction` (never in `body`), so this
    /// host registers no Observation dependency on the reminder list. Lets the
    /// hero's `checkup.view` inherit the retired standalone tile's superior
    /// routing: straight to the prefilled measure / check-in surface.
    @Environment(MeasurementRemindersStore.self) private var remindersStore
    /// 1.7: the medication fact and the dose hints follow the confirmed
    /// today rows. Optional, so a host without the store keeps the server's.
    @Environment(MedicationsStore.self) private var medicationsStore: MedicationsStore?
    /// The score pages the ring and the morning's score cards open.
    @Environment(DerivedInsightsStore.self) private var derivedStore
    @State private var scoreDetail: InsightsScoreCardDetail?

    var body: some View {
        content
            .sheet(item: $scoreDetail) { detail in
                InsightsScoreDetailRoute(
                    detail: detail,
                    onSelectMetric: { router.selectInsightsMetric($0) },
                    onSelectMood: { router.selectInsightsSpecial(.mood) }
                )
            }
            .task {
                // Server-authoritative. M2: no longer "warm only once": the
                // store re-reads after a profile-day change or when the last
                // read has aged (single-flighted, SWR-free).
                await store.refreshIfStale()
                // Midnight while the screen is open: the store checks the
                // profile day itself, so a device-zone event is only a nudge.
                for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                    await store.refreshIfStale()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !store.hasLoadedOnce {
            // First load in flight (or about to start on `.task`)
            // — paint the no-layout-shift skeleton from the first frame so the
            // hero never flashes empty → skeleton → data.
            TodayHeroSkeleton(isShortWindow: isShortWindow)
        } else {
            loaded
        }
    }

    @ViewBuilder
    private var loaded: some View {
        switch store.presentation {
        case .loading:
            TodayHeroSkeleton(isShortWindow: isShortWindow)
        case let .data(digest):
            // The hints stand under the hero as a section of their own, one
            // card gap apart, so the hero carries only the day's read.
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                let medicationState = medicationsStore?.todayState ?? .unknown
                TodayHeroCard(
                    digest: digest,
                    onRingTap: { openScore(.health) },
                    onLeadTap: { TodayMorningPresentation.openBriefing(router) },
                    isShortWindow: isShortWindow,
                    medicationState: medicationState
                )
                TodayHeroWorthALookSection(
                    items: MedicationDigestFilter.visible(digest.rail, state: medicationState),
                    coachActionInFlight: store.coachActionInFlight,
                    onAction: handleAction,
                    onDismiss: { itemKey in Task { await store.dismiss(itemKey: itemKey) } }
                )
            }
            .hlContainerGap(HLLayout.cardGap)
        case let .morning(morning, digest):
            morningBlock(morning, digest: digest)
        case .error:
            Self.retryCard { Task { await store.refresh() } }
        case .hidden:
            EmptyView()
        }
    }

    /// Server 1.50 (#203): the morning read in the hero's place, in the
    /// server's order: the sentence with the health score's ring, the night
    /// and today's card, then "To do today" built from the digest's rows,
    /// the hints with the same actions and swipe as in "Worth a look". That
    /// card takes the place of "Worth a look", so its rows never stand twice.
    private func morningBlock(_ morning: DailyMorning, digest: DailyDigest) -> some View {
        let medicationState = medicationsStore?.todayState ?? .unknown
        return VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            TodayMorningLeadCard(
                lead: morning.lead,
                digest: digest,
                onRingTap: { openScore(.health) },
                onLeadTap: { TodayMorningPresentation.openBriefing(router) },
                isShortWindow: isShortWindow
            )
            TodayMorningCards(cards: morning.cards, isShortWindow: isShortWindow, onOpen: openMorningTarget)
            let medicationLine = medicationsStore?.todayMedicationLine() ?? .none
            TodayMorningToDoCard(
                title: TodayMorningPresentation.toDoTitle(morning),
                entries: TodayToDoSnooze.visible(
                    TodayMorningPresentation.toDoEntries(
                        digest,
                        medicationState: medicationState,
                        medicationLine: medicationLine
                    ),
                    holds: store.activeToDoHolds(),
                    now: .now
                ),
                coachActionInFlight: store.coachActionInFlight,
                canTakeDose: Self.canTakeDose(medicationLine),
                onCommand: handleToDo
            )
        }
        .hlContainerGap(HLLayout.cardGap)
    }

    // MARK: - Action routing (intent → native surface)

    /// Maps a priority-card action onto its native destination
    /// (``TodayHeroActionRoute``, mirroring the web deep-link map) and goes
    /// (``TodayHeroActionPerformer``, shared with the ask card).
    private func handleAction(_ item: DailyPriorityItem, _ action: DailyPriorityItem.Action) {
        TodayHeroActionPerformer(
            router: router,
            remindersStore: remindersStore,
            store: store,
            onOpenVorsorge: onOpenVorsorge,
            onShowIntakes: onShowIntakes
        )
        .perform(TodayHeroActionRoute.resolve(intent: action.intent, href: action.href), railKind: item.kind)
    }

    /// "Genommen" stands where the line names an open dose.
    static func canTakeDose(_ line: TodayMedicationLine) -> Bool {
        switch line {
        case .due, .overdue: true
        case .allTaken, .none: false
        }
    }

    /// A row of "To do today" asks for something (``TodayToDoCommand``).
    private func handleToDo(_ command: TodayToDoCommand) {
        switch command {
        case let .open(.perform(action), entry), let .main(.perform(action), entry):
            performToDo(action, railKind: TodayMorningPresentation.railKind(for: entry))
        case .open(.showIntakes, _):
            onShowIntakes()
        case .main(.takeNextDose, _):
            takeNextDose()
        case let .main(.hide(itemKey), _):
            Task { await store.dismiss(itemKey: itemKey) }
        case let .later(entry, span):
            store.snoozeToDo(key: entry.baseID, until: TodayToDoSnooze.until(span, now: .now))
        case let .answer(item, action):
            handleAction(item, action)
        }
    }

    /// A row's own action, routed like the hero's hints.
    private func performToDo(_ action: DailyPriorityItem.Action, railKind: String) {
        TodayHeroActionPerformer(
            router: router,
            remindersStore: remindersStore,
            store: store,
            onOpenVorsorge: onOpenVorsorge,
            onShowIntakes: onShowIntakes
        )
        .perform(TodayHeroActionRoute.resolve(intent: action.intent, href: action.href), railKind: railKind)
    }

    /// The dose the medications line names is marked taken through the
    /// app's own intake path (with its undo). Where that takes more than one
    /// step (an injection's site), the intake sheet opens instead.
    private func takeNextDose() {
        guard let medicationsStore, let dose = medicationsStore.nextTakeableDose() else {
            onShowIntakes()
            return
        }
        Task { _ = await medicationsStore.markIntakeQuickUndoable(intakeId: dose.id, status: .taken) }
    }

    /// Where a morning card or one of its lines leads
    /// (``TodayMorningPresentation/target(for:)``).
    private func openMorningTarget(_ target: TodayMorningTarget) {
        switch target {
        case let .score(score): openScore(score)
        case let .route(route): TodayMorningPresentation.open(route, router: router)
        case .none: break
        }
    }

    /// A score's own page, the sheet the score row of Home D opens.
    private func openScore(_ score: TodayScoreTile.Score) {
        TodayScoreDetail.open(score, store: derivedStore, router: router) { scoreDetail = $0 }
    }
}

// MARK: - The hero card

struct TodayHeroCard: View {
    let digest: DailyDigest
    let onRingTap: () -> Void
    /// The sentence opens the daily briefing on the Insights overview.
    var onLeadTap: () -> Void = {}
    /// The loading skeleton draws this card with a shimmer circle in the
    /// ring's place, so both have one height.
    var isPlaceholder = false
    /// In a short window the card stays at or under
    /// ``TodayLayout/shortWindowHeroHeight``: the lead keeps two lines and
    /// the facts stay beside the ring until an accessibility size.
    var isShortWindow = false
    /// 1.7: what the medication fact may say (``MedicationDigestFilter``).
    var medicationState: MedicationTodayState = .unknown

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The lead stays a heading but never pushes the facts down the page.
    static let leadLineLimit = TodayLayout.standardLeadLines

    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                leadText
                readRow
            }
            // Across a wide iPad the card spans the column, its read does
            // not: the lead keeps a reading length and the ring stays beside
            // the facts as one group (``TodayLayout/heroReadWidth(contentWidth:)``).
            .frame(maxWidth: TodayLayout.heroReadMaximumWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Lead (full width, ABOVE everything)

    /// The day's sentence is its OWN full-width row (operator b227:
    /// "Überschrift gehört über den Wert, nicht daneben"), running text at
    /// most three lines. It reads as prose, so the area header under the card
    /// stays the only semibold line of its size. At accessibility sizes it
    /// wraps freely, so nothing is cut where the text is needed most.
    private var leadText: some View {
        TodayLeadSentence(
            text: digest.lead,
            lineLimit: TodayLayout.leadLineLimit(
                isShortWindow: isShortWindow,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            ),
            onOpenBriefing: onLeadTap,
            accessibilityIdentifier: "dashboard.todayHero.lead"
        )
        .allowsHitTesting(!isPlaceholder)
    }

    // MARK: Read row (column beside the ring)

    private var stacked: Bool {
        TodayLayout.stacksRead(dynamicTypeSize, isShortWindow: isShortWindow)
    }

    private var readLayout: TodayHeroReadLayout {
        .resolve(
            hasScore: Self.availableScore(digest) != nil,
            hasLeftContent: TodayHeroFacts.hasContent(digest),
            stacked: stacked
        )
    }

    /// One row under the lead: the facts on the left, the ring on the right,
    /// both on one vertical centre. Without a score the facts take the width
    /// and Rest Mode stands under them; without facts the ring stands
    /// centred rather than beside an empty half.
    @ViewBuilder
    private var readRow: some View {
        let layout = readLayout
        let column = TodayHeroFacts(
            digest: digest,
            columns: layout.factColumns(factCount: TodayHeroFacts.facts(digest).count, stacked: stacked),
            wrapsValues: dynamicTypeSize.isAccessibilitySize,
            medicationState: medicationState
        )
        switch layout {
        case .columnBesideRing:
            HStack(alignment: .center, spacing: HLLayout.cardGap) {
                column
                    .frame(maxWidth: .infinity, alignment: .leading)
                ring
                    .frame(width: Self.ringColumnWidth)
            }
        case .columnAboveRing:
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                column
                ring
                    .frame(maxWidth: .infinity)
            }
        case .ringCentred:
            ring
                .frame(maxWidth: .infinity)
        case .columnFullWidth:
            VStack(alignment: .leading, spacing: HLSpace.md) {
                column
                ForEach(TodayHeroFacts.footnotes(digest), id: \.self) { line in
                    TodayHeroFootnote(text: line, alignment: .leading)
                }
            }
        case .none:
            EmptyView()
        }
    }

    private var ring: some View {
        TodayHeroScoreRing(digest: digest, onTap: onRingTap, isPlaceholder: isPlaceholder)
    }

    /// Beside the facts the ring's column keeps one width, wide enough for
    /// its word, so a footnote wraps under the ring instead of pushing the
    /// facts into a narrower column.
    static let ringColumnWidth: CGFloat = 128

    /// **The availability gate.** The score itself
    /// is SERVER-computed — `Math.round(mean(eligible pillars))` over the
    /// composition the health-score-config route resolves — and iOS never
    /// recomputes or reweights. What the client owns is availability: a
    /// digest without a score means zero available inputs, and the ring
    /// disappears from the dashboard entirely — no empty state, no
    /// explainer, no provisional face. Any present score renders unchanged,
    /// however narrow its backing subset: a one-input score is that input's
    /// score, by decision.
    static func availableScore(_ digest: DailyDigest) -> DailyDigest.Score? {
        digest.score
    }

    /// The Insights diameter (`InsightsTileSurface` / `InsightsScoreCardsBlock`
    /// render at 96 pt). The hero ring stands ALONE, so it keeps the full 96 pt
    /// rather than the 84 pt 3-up shrink the score-rings row uses.
    static let ringDiameter: CGFloat = 96
}

// MARK: - The score ring

/// The health score's ring with what goes with it, as the hero has always
/// drawn it: the number, "provisional" while last night's sleep is missing,
/// the steady weeks and Rest mode for VoiceOver, the door into Insights. The
/// hero stands it beside its facts, the morning beside its sentence (dev
/// #203). Draws nothing for a digest without a score.
struct TodayHeroScoreRing: View {
    let digest: DailyDigest
    let onTap: () -> Void
    var isPlaceholder = false

    private typealias Hero = TodayHeroCard

    var body: some View {
        if let score = Hero.availableScore(digest) {
            ringLockup(score: score)
        }
    }

    /// The score ring as every score ring stands (``HLScoreRingLockup``): in
    /// the colour of the number's band (`numberBand`, else `band`, as on the
    /// web), the band's word in its spoken label only. The provenance statement is
    /// spoken, not painted (see `ringAccessibilityLabel`).
    private func ringLockup(score: DailyDigest.Score) -> some View {
        let fraction = max(0, min(1, score.value / 100))
        return Button(action: onTap) {
            VStack(spacing: HLSpace.sm) {
                // The name, the score and the steady weeks reach VoiceOver
                // through `ringAccessibilityLabel`.
                ringGraphic(score: score, fraction: fraction)
                // Last night's sleep is still missing: one word with
                // the score it qualifies, no sentence of its own.
                if digest.sleepPending {
                    Text(verbatim: TodayHeroCopy.provisional)
                        .hlText(.footnote)
                        .accessibilityHidden(true) // Spoken in the ring's label.
                }
                // The pillar a green number leaves unsaid (server 1.50
                // `bandSetterLine`) no longer stands under the ring, as in
                // the score row (Alex, 28 Nov 2026): the score's page says it.
            }
        }
        .hlPressable()
        .allowsHitTesting(!isPlaceholder)
        .accessibilityHint(Text(verbatim: TodayHeroCopy.ringLink(metric: TodayHeroCopy.scoreLabel)))
        .accessibilityIdentifier("dashboard.todayHero.scoreRing")
    }

    @ViewBuilder
    private func ringGraphic(score: DailyDigest.Score, fraction: Double) -> some View {
        if isPlaceholder {
            HLSkeleton(.circle, width: Hero.ringDiameter, height: Hero.ringDiameter)
        } else {
            HLScoreRingLockup(
                fraction: fraction,
                value: String(Int(score.value.rounded())),
                tone: Self.ringTone(score),
                diameter: Hero.ringDiameter,
                accessibilityLabel: Self.ringAccessibilityBase(score),
                accessibilityDetail: Self.ringAccessibilityDetail(score: score, digest: digest)
            )
        }
    }

    // MARK: Derivations (render-only)

    /// The ring's tone: the band of the number (`numberBand`, else `band`),
    /// neutral without a known band.
    static func ringTone(_ score: DailyDigest.Score) -> HLScoreRingTone {
        .healthScore(score.ringBand)
    }

    // The nil-score branches (`ringFraction` 0,
    // `ringValue` en-dash, the "provisional" VoiceOver face) were DELETED with
    // the provisional face itself: the ring renders only through
    // `availableScore`, so every derivation now takes the score it renders.

    /// The ring's whole statement, spoken once: "Gesundheitsscore 62 von
    /// 100, mittel. Vorläufig". The words painted under the ring are hidden
    /// from VoiceOver, because this label already carries them; `of 100`
    /// goes through the catalog like every other ring's.
    static func ringAccessibilityLabel(score: DailyDigest.Score, digest: DailyDigest) -> String {
        HLScoreRingLockup.spokenLabel(
            ringAccessibilityBase(score),
            tone: ringTone(score),
            isLoad: false,
            detail: ringAccessibilityDetail(score: score, digest: digest)
        )
    }

    /// "Gesundheitsscore 62 von 100": what stands before the band word.
    static func ringAccessibilityBase(_ score: DailyDigest.Score) -> String {
        String(localized: "\(TodayHeroCopy.scoreLabel) \(String(Int(score.value.rounded()))) of 100")
    }

    /// What follows the band word: "provisional", the footnotes (steady
    /// weeks, Rest Mode), which are not painted under the ring, and the
    /// chosen composition. `nil` with none. The pillar the number leaves
    /// unsaid is said on the score's page, as for the score row.
    static func ringAccessibilityDetail(score: DailyDigest.Score, digest: DailyDigest) -> String? {
        var parts: [String] = []
        if digest.sleepPending { parts.append(TodayHeroCopy.provisional) }
        parts += TodayHeroFacts.footnotes(digest)
        if score.runsOnChosenComposition { parts.append(HealthScorePresentation.chosenCompositionA11y) }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }
}
