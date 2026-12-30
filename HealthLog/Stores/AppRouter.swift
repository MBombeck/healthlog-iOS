import Foundation
import SwiftUI

/// Zentrale Route-State-Holder für Tab-Selection + per-Tab-NavigationPath.
///
/// Vorher hat `AuthenticatedShell` `selectedTab` lokal gehalten — Deep Links
/// hätten den Tab nicht von außen ändern können. Mit diesem Observable
/// liest die Shell den Tab aus dem Environment, und `DeepLinkRouter.handle(_:)`
/// flippt ihn über `apply(_:)` plus pusht den passenden NavigationPath-Eintrag.
///
/// Cold-Start-Pattern: wenn `apply(_:)` vor erfolgreichem Auth-Bootstrap
/// aufgerufen wird (Tap auf Push-Banner während App noch nicht ready), parkt
/// die Route in `pendingRoute`. `RootView` konsumiert sie nach dem
/// `phaseKey == "auth"`-Switch.
@MainActor
@Observable
final class AppRouter {
    var selectedTab: AuthenticatedShell.TabIdentifier = .home
    var homePath: NavigationPath = .init()
    var medsPath: NavigationPath = .init()
    var insightsPath: NavigationPath = .init()
    var morePath: NavigationPath = .init() {
        // The More row pushes the timeline by value; its landing on an empty
        // stack is the person's opening, so a phone turns across.
        didSet { noteTimelineOpening(from: oldValue, to: morePath) }
    }

    /// True while the router itself moves a page onto the More stack because
    /// the window changed its layout. Such a move is no opening by the person.
    @ObservationIgnored var isMovingPagesForLayout = false

    /// Z1 — how far the shell and its screens have taken the request counters
    /// (``AppRouter+ShellRequests``). Lives here so it outlasts a shell the
    /// app lock took off screen.
    @ObservationIgnored var shellRequestMarks = ShellRequestMarks()

    /// True while the app lock is due or up, or not yet decided: from a real
    /// trip to the background until the foreground stands or Face ID passed.
    /// Every one-shot request stays parked until then
    /// (``AppRouter+ShellRequests``). Set by `RootView`.
    var holdsRequests = false

    /// One path per sidebar tab (regular width only). A tab that disappears
    /// takes its path with it (``applyShellLayout(_:)``).
    var sectionPaths: [SidebarDestination: NavigationPath] = [:]
    /// What the shell last reported it can show. Until then: no sidebar.
    var shellLayout: ShellLayout = .initial
    /// VISIT — the booked visit a push or `visit.view` named (``AppRouter+PushPaths``).
    var focusedVisitId: String?
    /// The timeline's store and the person's openings of it (``TimelineSession``).
    let timeline = TimelineSession()

    /// Geparkte Route für Cold-Start-from-Tap. Konsumiert + geleert von
    /// `consumePendingRoute()` sobald der Auth-Bootstrap fertig ist.
    private(set) var pendingRoute: DeepLinkRoute?

    /// Transient flag observed by `AuthenticatedShell` to
    /// surface `MoodQuickEntrySheet` when a mood-reminder action handler
    /// signals "open the quick-capture surface" (taps on the body of a
    /// `MOOD_REMINDER` push, or the `mood.log.now` action). Modeled as
    /// a counter rather than `Bool` so back-to-back triggers always re-
    /// present the sheet even if the shell hasn't yet processed the
    /// previous edge — matches the haptic-pulse counter pattern in
    /// `AuthenticatedShell.captureTapPulse`.
    ///
    /// Counter rather than route because the sheet is sheet-state, not
    /// navigation-state — it doesn't push onto a `NavigationPath` and a
    /// `DeepLinkRoute` would mix mental models. The shell flips the tab
    /// to `.home` first (so the sheet covers a recognisable surface)
    /// then presents the sheet.
    private(set) var moodQuickEntryRequestCount: Int = 0

    /// v0.14.x Q — transient counter observed by `AuthenticatedShell` to
    /// surface the medication quick-intake confirm sheet. Driven by the
    /// Home-Screen Quick Action "Log an intake" hand-off (consumed in
    /// `RootView` from a `CaptureRequestStore` marker). Counter rather than
    /// `Bool` so back-to-back invocations always re-present the sheet even if
    /// the shell hasn't processed the previous edge — same pattern as
    /// `moodQuickEntryRequestCount`. The sheet is sheet-state (not
    /// navigation-state) so it doesn't push onto any `NavigationPath`.
    private(set) var medicationQuickIntakeRequestCount: Int = 0

    /// #191 QoL — bumped when "Symptom" is picked from the capture picker.
    /// Today observes it and pushes the symptom quick entry on its own stack,
    /// the same page its quick-actions row opens. Counter for the same
    /// reason as ``moodQuickEntryRequestCount``. Set only by
    /// ``requestSymptomQuickEntry()`` (`AppRouter+SymptomEntry.swift`).
    var symptomQuickEntryRequestCount: Int = 0

    /// #186 — the dose a reminder tap is about, parked for the Meds list to
    /// scroll to and mark (``MedicationReminderLanding``). One-shot: the list
    /// takes it with ``consumeMedicationLanding()``.
    /// Set by ``openMedicationsList(for:)`` (`AppRouter+MedicationLanding.swift`).
    var pendingMedicationLanding: MedicationReminderLanding?
    /// **D3 #12** — whether a medication is hidden from the Meds list on this
    /// device; wired to `MedicationVisibilityStore`. `nil` hides nothing.
    @ObservationIgnored var isHiddenFromMedicationsList: (@MainActor (String) -> Bool)?
    /// The search field of the sidebar has the keyboard; two-way, so Cmd-F
    /// opens it and the field's own cancel gives it back (``requestSearch()``).
    var isSidebarSearchPresented = false
    /// Whether a module is on for the account; wired to ``ModuleGate``. A
    /// link into a switched-off module lands on Home with a notice
    /// (``AppRouter+ModuleOff``). `nil` treats every module as on.
    @ObservationIgnored var isModuleEnabled: (@MainActor (ModuleKey) -> Bool)?
    /// The notice Home shows after a link led into a switched-off module.
    /// Set by ``landOnHome(moduleOff:)``, cleared by the banner.
    var moduleOffNotice: ModuleOffNotice?

    /// Transient counter observed by
    /// `InsightsScreen` so the `.coach` deep-link surfaces the new
    /// `AskCoachSheet` instead of silently landing on Insights with no
    /// further action. Mirrors `moodQuickEntryRequestCount` — the sheet
    /// is sheet-state (not navigation-state), so it doesn't push onto
    /// any `NavigationPath`. Counter rather than `Bool` so back-to-back
    /// invocations always re-present the sheet even if Insights hasn't
    /// processed the previous edge yet.
    private(set) var askCoachRequestCount: Int = 0

    /// Re-tap-to-root for the Insights tab. The Insights container drives
    /// its surface with a LOCAL `@State selection` (not a router `NavigationPath`
    /// like `MoreScreen`), so re-tapping the active Insights tab can't be reset
    /// by clearing a path here. Instead the shell bumps this counter on an
    /// Insights re-tap; `InsightsContainerScreen` observes it and resets to
    /// `selection = .overview` (pager index 0). Counter (not `Bool`) so
    /// back-to-back re-taps always re-fire the reset. Standard iOS behaviour:
    /// tapping the already-selected tab returns it to its root.
    private(set) var insightsRootRequestCount: Int = 0

    /// **v0.12 W0-1/W0-3** — the metric slug a `.insights(metric:)` deep link
    /// wants the Insights pager to scroll to. The Insights container drives its
    /// surface with a LOCAL `@State selection` (the swipe pager — NOT a router
    /// `NavigationPath`), so a deep link cannot push a typed route onto a stack
    /// the way Meds/More do. Instead the router parks the requested slug here +
    /// bumps `insightsMetricRequestCount`; `InsightsContainerScreen` observes the
    /// counter and maps the slug onto `selection = .metric(kind)` (or a special
    /// page). This replaces the dead `InsightsDetailRoute` ghost type that was
    /// appended to `insightsPath` and consumed nowhere. `nil` (with a
    /// bumped counter) means "Insights root / Übersicht".
    private(set) var pendingInsightsMetricSlug: String?

    /// The score a widget ring was tapped for (#379), until Home opens
    /// its page (``TodayScoreLink``).
    private(set) var pendingScore: HeroRingID?

    /// Counter paired with `pendingInsightsMetricSlug` so back-to-back deep links
    /// to the same metric always re-fire the selection even if the container
    /// hasn't processed the previous edge yet (same pattern as the other
    /// request counters above).
    private(set) var insightsMetricRequestCount: Int = 0

    /// v0.12 W0-fix (review H1) — high-water mark of the last
    /// `insightsMetricRequestCount` the container has consumed. Makes the parked
    /// slug **one-shot**: `consumePendingInsightsMetric()` returns a slug exactly
    /// once per bump, so a bare container re-appear (tab switch / scenePhase /
    /// parent invalidation) with NO new deep link does not re-snap the pager back
    /// to the last deep-linked metric. Lives on the router (not container `@State`)
    /// so it survives container re-creation.
    private var lastConsumedInsightsCount: Int = 0

    /// The server invite token (`hlv_<64 hex>`)
    /// parked from an `.invite` deep link (web QR / universal link / custom
    /// scheme). **AUTH-AGNOSTIC, unlike `pendingRoute`:** the normal pending-route
    /// mechanism only fires *after* `.authenticated` (`RootView` consumes it post-
    /// auth), but an invite must surface *before* auth — it drives the
    /// unauthenticated onboarding registration flow. So `.invite` is parked here
    /// regardless of auth phase, and `OnboardingFlow` consumes it one-shot.
    ///
    /// Sensitive secret — never logged. One-shot via `consumePendingInviteToken()`.
    private(set) var pendingInviteToken: String?

    /// Transient counter bumped when an invite link is
    /// opened while the user is ALREADY signed in. An invite drives *registration*
    /// (creating a new account); it can't be applied to a session that already has
    /// one, so rather than silently swallow the tap, `AuthenticatedShell` observes
    /// this counter and surfaces a calm, non-destructive notice ("an invite can't
    /// be applied to an account you're already signed into"). Counter (not `Bool`)
    /// so back-to-back invite taps always re-present even before the shell
    /// processes the previous edge — same pattern as the other request counters.
    /// The token itself is NOT parked in this case (it would dead-end / risk a
    /// scary re-register), so nothing sensitive is held; only the fact-of-tap.
    private(set) var inviteWhileSignedInNoticeCount: Int = 0

    /// The metric kind a "jetzt messen" Vorsorge action
    /// wants the `MeasureSheetView` to open prefilled to. Parked here (with a
    /// bumped `measurePrefillRequestCount`) by the Home Vorsorge tile;
    /// `AuthenticatedShell` observes the counter, flips to `.home`, and presents
    /// the measure sheet seeded to this kind. `nil` means "no prefill" (the
    /// central Erfassen path). Sheet-state, not nav-state — so it doesn't push
    /// onto any `NavigationPath`.
    private(set) var pendingMeasurePrefillKind: MetricKind?

    /// Counter paired with `pendingMeasurePrefillKind` so back-to-back "jetzt
    /// messen" taps always re-present the sheet even if the shell hasn't
    /// processed the previous edge (same pattern as the other request counters).
    private(set) var measurePrefillRequestCount: Int = 0

    /// Bumped each time a link from outside the app (a notification, a widget,
    /// a URL) is applied. A form sheet without unsaved input closes on it
    /// (``HLDiscardGuard``). A sheet on a screen the link pops off the stack
    /// goes with that screen, input or not, as it always has.
    private(set) var deepLinkArrivalCount: Int = 0

    /// Bumped by the shell's Cmd-R. Every page with a pull-to-refresh that is
    /// on screen runs its refresh (``View/hlRefreshCommand(_:)``). Counter, not
    /// `Bool`, so a second Cmd-R refreshes again.
    private(set) var refreshRequestCount: Int = 0

    /// Bumped by ``requestCapture()`` in a regular window, where Log is no tab
    /// but the "+" of the tab roots: the shell opens the picker on the edge.
    private(set) var captureRequestCount: Int = 0

    init() {}

    /// Request the prefilled measure sheet for `kind`.
    /// Flips the tab to `.home` first so the sheet covers a recognisable
    /// surface, then bumps the counter the shell observes. Mirrors
    /// ``requestMoodQuickEntry()``.
    func requestMeasure(prefill kind: MetricKind) {
        selectedTab = .home
        homePath = .init()
        pendingMeasurePrefillKind = kind
        measurePrefillRequestCount &+= 1
    }

    /// Consume the parked measure-prefill kind exactly once (clear on read).
    /// `AuthenticatedShell` reads it when its `measurePrefillRequestCount`
    /// observer fires; a re-appear without a fresh request returns `nil`.
    func consumeMeasurePrefillKind() -> MetricKind? {
        let kind = pendingMeasurePrefillKind
        pendingMeasurePrefillKind = nil
        return kind
    }

    /// Consume the parked invite token exactly once (clear
    /// on read), mirroring the other one-shot consume patterns. `OnboardingFlow`
    /// reads it to auto-open the prefilled `RegistrationSheet`; a second read
    /// returns `nil` so a re-appear (scenePhase / tab churn) doesn't re-trigger
    /// the invite flow.
    func consumePendingInviteToken() -> String? {
        guard let token = pendingInviteToken else { return nil }
        pendingInviteToken = nil
        return token
    }

    /// `healthlog://score/<ring>`: Home, with that score's page over it.
    func requestScore(_ ring: HeroRingID) {
        selectedTab = .home
        homePath = .init()
        pendingScore = ring
    }

    /// The parked score, once.
    func consumePendingScore() -> HeroRingID? {
        guard !holdsRequests else { return nil }
        defer { pendingScore = nil }
        return pendingScore
    }

    /// v0.12 W0-fix (review H1) — consume the parked Insights metric slug exactly
    /// once per `insightsMetricRequestCount` bump. Returns the OUTER optional
    /// `.none` when there is no fresh (unconsumed) request — the caller must then
    /// do nothing (this is what stops the stale re-snap on every `onAppear`). When
    /// a fresh request exists, returns `.some(slug)` where the INNER `slug` may be
    /// `nil` (= "Übersicht / root"). Clears the parked slug on consume.
    func consumePendingInsightsMetric() -> String?? {
        guard !holdsRequests, insightsMetricRequestCount > lastConsumedInsightsCount else { return .none }
        lastConsumedInsightsCount = insightsMetricRequestCount
        let slug = pendingInsightsMetricSlug
        pendingInsightsMetricSlug = nil
        return .some(slug)
    }

    /// Unify the tile tap. Lands the operator IN the Insights tab
    /// on `kind`'s metric page via the existing `.insights(metric:)` deep link
    /// (switches `selectedTab` → `.insights`, parks the slug, bumps the request
    /// counter so `InsightsContainerScreen` selects the pager page). This is the
    /// fix for the operator's "tapping a Dashboard tile opens a separate page,
    /// not the Insights metric page" report: previously the Dashboard PUSHED the
    /// same `InsightsMetricScreen` onto the Home `NavigationStack`, so it was a
    /// second navigation INSTANCE of the screen on the wrong tab. The deep link is
    /// availability-gated downstream (`tryApplyStagedMetric`), so it relies on
    /// the IC availability fix to reliably land on the metric rather than the
    /// overview.
    /// **The dead-tap safety net.**
    ///
    /// The `guard` used to `return` after a log line. The doc above still says
    /// "none today for charted kinds"; that has not been true for a while —
    /// four kinds ship a dashboard tile and no Insights slug, so their tile
    /// looked tappable and did nothing at all, with the only evidence in a log
    /// nobody reads. Silence is the worst possible outcome here: the operator
    /// cannot tell a missing slug from a stuck app.
    ///
    /// The fallback lands on `MeasurementListScreen(kind:)` — the per-kind
    /// values table on the Mehr stack, the same screen the manual path
    /// (Mehr → Messwerte → row) reaches. It is a step sideways from the
    /// intended Insights page, not a substitute, but it shows the operator
    /// their data for that metric instead of nothing.
    ///
    /// The four slugs get wired properly in a later build; this net exists so
    /// that fixing them is an improvement rather than a prerequisite, and so a
    /// future kind added without a slug degrades visibly instead of silently.
    func selectInsightsMetric(_ kind: MetricKind) {
        // b241 Fix 1 — mood is NOT a `Measurement`: its 483 rows are `MoodEntry`s
        // served only by `/api/mood-entries` (`MoodStore`/`MoodRepository`), never
        // by `/api/measurements`. Routing a mood tile tap through the slug-less
        // fallback landed the operator on `MeasurementListScreen(kind: .mood)`,
        // which queries `/api/measurements` and is therefore ALWAYS empty
        // ("Noch keine Messungen") even though the mood history is full. Route the
        // tap to the dedicated Mood Insights special page instead — the same
        // navigable surface (`InsightsMoodPage`) the wellness-sheet mood
        // contributor reaches, which reads `MoodStore.entries` (the real data).
        if kind == .mood {
            selectInsightsSpecial(.mood)
            return
        }
        // RMSSD has no page of its own: it is the HRV page's measure whenever
        // the account has any (``HRVMeasureRule``), so its tile opens there.
        let pageKind: MetricKind = kind == .hrvRMSSD ? .hrv : kind
        guard let slug = InsightsTabSlug.slug(forKind: pageKind) else {
            HLLog.ui.notice(
                "selectInsightsMetric: no Insights slug for \(kind.rawValue) — falling back to the values table"
            )
            showMeasurementList(kind)
            return
        }
        applyImmediate(.insights(metric: slug))
    }

    /// Pushes the per-kind values table onto the Mehr stack.
    /// Mirrors ``requestSettingsAssistant()``'s stack-root-then-push shape.
    func showMeasurementList(_ kind: MetricKind) {
        let resolution = Self.resolve(
            .section(.measurements),
            sizeClass: shellLayout.sizeClass,
            enabledSections: shellLayout.enabledSections
        )
        if case let .select(tab) = resolution {
            // The Messwerte sidebar tab: the table above its picker.
            var path = NavigationPath()
            path.append(MeasurementListRoute(kind: kind))
            sectionPaths[.measurements] = path
            selectedTab = tab
            return
        }
        selectedTab = .more
        morePath = .init()
        morePath.append(MeasurementListRoute(kind: kind))
    }

    /// Deep-nav into one of the three composite **special** Insights
    /// pages (mood / medications / workouts). Mirrors `selectInsightsMetric` but
    /// for pages that are NOT a chartable `MetricKind`: the wellness-score detail
    /// sheet's Stimmung contributor routes here so it lands on the navigable Mood
    /// Insights page (tab strip + swipe + back) instead of dead-ending. Parks the
    /// special page's layout slug; `InsightsContainerScreen` resolves it onto the
    /// pager via `InsightsSpecialPage.page(forSlug:)`.
    func selectInsightsSpecial(_ page: InsightsSpecialPage) {
        applyImmediate(.insights(metric: page.slug))
    }

    /// Invoked by the shell when the operator taps the ALREADY-active
    /// Insights tab. Pops the shared Insights stack to root and bumps the
    /// counter so the container resets its pager to Übersicht (index 0).
    func requestInsightsRoot() {
        insightsPath = .init()
        insightsRootRequestCount &+= 1
    }

    /// Switch to the Insights tab AND reset its
    /// pager to the Übersicht overview, where the device-health-notifications
    /// (ECG/AFib rhythm-events) card lives. Unlike `requestInsightsRoot` (which
    /// only resets the already-active tab), this also flips `selectedTab`, so a
    /// Home front-door tile can land the operator straight on the overview that
    /// hosts the rhythm-events card. The card self-suppresses when empty, so the
    /// tile only routes here when there ARE events — there is no per-card slug to
    /// deep-link, the overview is the canonical home of the card.
    func requestInsightsOverview() {
        selectedTab = .insights
        insightsPath = .init()
        insightsRootRequestCount &+= 1
    }

    /// Wendet eine Route auf den Router an. Wenn `isAuthenticated == false`,
    /// wird die Route in `pendingRoute` geparkt; sonst direkt angewendet.
    func apply(_ route: DeepLinkRoute, isAuthenticated: Bool) {
        // `.invite` drives the
        // *unauthenticated* onboarding registration flow, so it must surface
        // BEFORE auth (unlike `pendingRoute`, which only fires post-auth). Branch
        // on the live auth phase:
        //   • Unauthenticated → park the token; `OnboardingFlow` consumes it
        //     one-shot into the prefilled registration sheet.
        //   • Already signed in → an invite creates a NEW account; it cannot be
        //     applied to an existing session. Rather than silently drop the tap,
        //     bump a notice counter the shell surfaces as a calm, non-destructive
        //     message. We deliberately do NOT park the token here — there's no
        //     register to feed it to, and holding a registration secret on a
        //     signed-in session is pointless + risks a scary re-register prompt.
        if case let .invite(token) = route {
            if isAuthenticated {
                inviteWhileSignedInNoticeCount &+= 1
            } else {
                pendingInviteToken = token
            }
            return
        }
        guard isAuthenticated else {
            pendingRoute = route
            return
        }
        deepLinkArrivalCount &+= 1
        timeline.leaveAcrossForLink()
        applyImmediate(route)
    }

    /// Konsumiert eine geparkte Route. Aufgerufen von `RootView` nach dem
    /// Auth-Phase-Switch auf `.authenticated`. Idempotent — nach Konsum nil.
    func consumePendingRoute() {
        guard let route = pendingRoute else { return }
        pendingRoute = nil
        deepLinkArrivalCount &+= 1
        timeline.leaveAcrossForLink()
        applyImmediate(route)
    }

    /// Requests that `AuthenticatedShell` surface
    /// `MoodQuickEntrySheet`. Called by the mood-reminder action handler
    /// (`mood.log.now`) and by body-taps on `MOOD_REMINDER` pushes. Flips
    /// the tab back to `.home` first so the sheet covers a recognisable
    /// surface — the user opened a quick-capture intent, not a tab
    /// navigation. Increments a counter so back-to-back invocations
    /// re-present the sheet even before the shell's `.onChange` has
    /// resolved the previous edge.
    func requestMoodQuickEntry() {
        if isOff(.mood) {
            landOnHome(moduleOff: .mood)
            return
        }
        selectedTab = .home
        homePath = .init()
        moodQuickEntryRequestCount &+= 1
    }

    /// Requests that `AuthenticatedShell` surface the
    /// capture picker. Called when the app foregrounds with a pending
    /// "Erfassen" control marker (`OpenCaptureIntent` → `CaptureRequestStore`
    /// → `RootView` consume). Reuses the *same* mechanism a tap on the centre
    /// "Erfassen" action slot uses: flipping `selectedTab` to `.measure` makes
    /// the shell's existing `onChange(of: selectedTab)` present the capture
    /// sheet and snap the tab back, so there's one capture-entry code path,
    /// not two. No counter needed — the tab-flip + snap-back is itself
    /// edge-triggered by the shell.
    func requestCapture() {
        // A regular window builds no Log tab; selecting it there would pick
        // a tab that does not exist.
        if Self.capturesThroughTab(sizeClass: shellLayout.sizeClass) {
            selectedTab = .measure
        } else {
            captureRequestCount &+= 1
        }
    }

    /// Whether Log is a tab: compact, and before a size class is known. A
    /// regular window opens the picker from the "+" of its tab roots.
    nonisolated static func capturesThroughTab(sizeClass: UserInterfaceSizeClass?) -> Bool {
        sizeClass != .regular
    }

    /// Cmd-R: refresh what is on screen.
    func requestRefresh() {
        refreshRequestCount &+= 1
    }

    /// v0.14.x Q — requests that `AuthenticatedShell` surface the medication
    /// quick-intake confirm sheet. Called when the app foregrounds with a
    /// pending `.medication` Quick-Action marker (Home-Screen long-press →
    /// "Log an intake" → `CaptureRequestStore` → `RootView` consume). Flips the
    /// tab back to `.home` first so the sheet covers a recognisable surface (the
    /// user invoked a quick-capture intent, not a tab navigation), then bumps
    /// the counter the shell observes. Mirrors `requestMoodQuickEntry()`.
    func requestMedicationQuickIntake() {
        if isMedicationsOff {
            landOnHome(moduleOff: .medications)
            return
        }
        selectedTab = .home
        homePath = .init()
        medicationQuickIntakeRequestCount &+= 1
    }

    /// Lands the operator on Settings → Assistant ("KI"-Hub), where
    /// the server AI provider / BYO key is configured. Called from the Coach's
    /// "External AI needs a server provider" surface (`CoachSourceChoiceView`)
    /// so tapping "Externe KI" without a provider routes to setup instead of
    /// silently bouncing. Pushes `.root` THEN `.assistant` so the back stack is
    /// Mehr → Settings → Assistant (mirrors the `.settingsNotifications` route).
    func requestSettingsAssistant() {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(SettingsRoute.assistant)
    }

    /// Web-parity `TodayHero` — lands the operator on Settings → Integrations,
    /// where a broken sync is reconnected. Called by the daily-digest rail's
    /// `sync.reconnect` action (web href `/settings/integrations`). Pushes
    /// `.root` THEN `.integrations` so the back stack is Mehr → Settings →
    /// Integrationen (mirrors ``requestSettingsAssistant()``).
    func requestSettingsIntegrations() {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(SettingsRoute.integrations)
    }

    /// #198: one connection's page under Settings → Integrationen, for
    /// the rail's `sync.open` of a quiet source. Back stack as above.
    func requestIntegration(_ route: IntegrationRoute) {
        requestSettingsIntegrations()
        morePath.append(SettingsRoute.integration(route))
    }

    /// Lands the operator on Settings → Integrationen →
    /// Apple-Health-Import, the ONE path by which an ECG recording can reach
    /// HealthLog today (`POST /api/import/apple-health-export`; there is no JSON
    /// ingest route and no HealthKit live-sync — GH #74). Called from the ECG
    /// surface's empty state, which would otherwise name a destination without
    /// being able to reach it. Pushes `.root` THEN `.integrations` THEN
    /// `.appleHealthImport` so the back stack retraces the real IA
    /// (Mehr → Einstellungen → Integrationen → Apple-Health-Import).
    func requestAppleHealthImport() {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(SettingsRoute.integrations)
        morePath.append(SettingsRoute.appleHealthImport)
    }

    /// Lands the operator on Settings → Integrationen → Apple Health,
    /// the screen that carries the ECG upload switch. Called from the ECG empty
    /// state when the switch is off: the honest answer to "why is this empty"
    /// is "the upload is off", and the honest form of that answer is the way to
    /// the switch, not a sentence about it. Pushes `.root` THEN `.integrations`
    /// THEN `.appleHealthDetail` so the back stack retraces the real IA.
    func requestAppleHealthSettings() {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(SettingsRoute.integrations)
        morePath.append(SettingsRoute.appleHealthDetail)
    }

    /// #390: the page of the entries that were not sent.
    func requestUnsentEntries() {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(SettingsRoute.unsentEntries)
    }

    /// #316: the three steps from any blood pressure monitor's own app to
    /// Apple Health, under Settings → Integrationen. Back stack as above.
    func requestVendorMonitor() {
        requestSettingsIntegrations()
        morePath.append(SettingsRoute.vendorMonitor)
    }

    /// #42 (v1.27.6) — lands the operator on the mental-health check-in surface
    /// (`MentalWellbeingScreen`). Called when a **screening reminder**
    /// (`PHQ9_SCORE` / `GAD7_SCORE` / `WHO5_SCORE`) is actioned: a screening sum
    /// score is NOT hand-entered on a numeric capture form, so the reminder's
    /// action starts the corresponding self-check instead. Flips to the More tab
    /// and pushes the `MentalWellbeingRoute` onto `morePath` (resolved by a
    /// `.navigationDestination(for:)` in `MoreScreen`), mirroring
    /// `requestSettingsAssistant()`. We route to the check-in *surface* (the
    /// instrument chooser) rather than auto-starting a specific instrument — the
    /// screen/store internals are owned by the parallel WHO-5 wave.
    func requestMentalWellbeingCheckIn() {
        openSidebarDestination(.mentalWellbeing)
    }

    /// W0-fix (review M1) — pure mapping from a med deep-link route to its typed
    /// detail payload, so the `.history` focus carried by a `…/history` reminder
    /// is unit-testable (the `NavigationPath` it is appended to is not
    /// introspectable). A regression that dropped `.history` here would be caught
    /// by `AppRouterNavigationTests`. Returns `nil` for non-medication routes.
    static func medicationDetailRoute(for route: DeepLinkRoute) -> MedicationDetailRoute? {
        switch route {
        case let .medication(id): MedicationDetailRoute(id: id)
        case let .medicationHistory(id): MedicationDetailRoute(id: id, focus: .history)
        default: nil
        }
    }

    private func applyImmediate(_ route: DeepLinkRoute) {
        switch route {
        case .dashboard:
            selectedTab = .home
            homePath = .init()
        case .coach:
            // Flip to Insights and pulse the
            // `askCoachRequestCount` counter so `InsightsScreen`
            // presents `AskCoachSheet`. Counter (not route) because
            // the sheet is sheet-state, not nav-state — it doesn't
            // push onto a `NavigationPath`, and back-to-back deep-links
            // re-present the sheet even before the previous edge is
            // consumed. The Insights tab is the host because Coach
            // belongs in the analytics surface, not Dashboard.
            selectedTab = .insights
            insightsPath = .init()
            askCoachRequestCount &+= 1
        case let .insights(metric):
            // v0.12 W0-1/W0-3 — Insights is a swipe pager driven by the
            // container's local `selection`, not a `NavigationPath`. Park the
            // requested slug + bump the counter; `InsightsContainerScreen`
            // resolves the slug onto its `selection`. Clearing `insightsPath`
            // also pops any pushed metric screen so the pager surface is shown.
            selectedTab = .insights
            insightsPath = .init()
            pendingInsightsMetricSlug = metric
            insightsMetricRequestCount &+= 1
        case .medications, .medicationDue:
            // The Meds tab list root: the med-reminder no-id fallback, and
            // since #186 a dose reminder, whose dose the list then marks.
            openMedicationsList(for: route)
        case .medication, .medicationHistory:
            // Kein dedizierter History-Screen — wir landen im Detail
            // mit History-Tab-Hint. Volle Web-Embed-History bleibt v0.3.x+.
            // W0-fix (review M1): the typed payload (incl. `.history` focus) is
            // built by the pure, unit-testable `medicationDetailRoute(for:)` so a
            // regression dropping the focus is caught by a test (NavigationPath
            // payloads themselves aren't introspectable).
            openMedicationDetail(for: route)
        case let .personalRecord(id):
            selectedTab = .more
            morePath = .init()
            morePath.append(PersonalRecordRoute(id: id))
        case .settingsNotifications, .checkups, .checkupsVisit, .checkupsSeries, .cycle, .timeline, .seizures, .seizureEvent,
             .labs, .settingsSecurity, .settingsIntegrations, .aboutMe, .score, .capture, .captureKind, .ownMetric:
            // Every More-stack screen a link opens, and what a widget's slot
            // opens on Home (see `+PushPaths`).
            applyMoreStackRoute(route)
        case .mood:
            // `healthlog://mood` (the systemSmall mood widget's
            // whole-tile tap) reuses the same central-CTA quick-entry path the
            // `mood.log.now` reminder action uses — no parallel surface.
            requestMoodQuickEntry()
        case .mentalWellbeing:
            // #42 (v1.27.6) — a screening reminder (PHQ9/GAD7/WHO5) opens the
            // mental-health check-in surface, never a numeric capture form.
            // Reuses the same push path as the in-app reminder-card action, so a
            // future server-supplied `healthlog://check-in` deep-link on a
            // screening push lands on the identical surface.
            requestMentalWellbeingCheckIn()
        case let .invite(token):
            // `apply(_:isAuthenticated:)` short-circuits
            // `.invite` before it reaches here, so this branch is only hit by a
            // direct `applyImmediate` (e.g. tests / future callers). Park the
            // token; the onboarding flow consumes it. No nav side-effect — the
            // invite surfaces in the unauthenticated onboarding shell, not a tab.
            pendingInviteToken = token
        case let .unknown(url):
            // Token-safe logging. A malformed invite link
            // resolves to `.unknown` and its query could carry a partial secret,
            // so we log the host/path only, never `url.absoluteString`.
            // Host + path are sanitized, non-sensitive values → `.public`.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.notifications.warning(
                "Unbekannte Deep-Link-Route — fallback auf Dashboard. Host=\(url.host ?? "", privacy: .public) Pfad=\(url.path, privacy: .public)"
            )
            selectedTab = .home
            homePath = .init()
        }
    }
}

// MARK: - NavigationPath payload types

// The `InsightsDetailRoute` ghost type was removed. It was
// appended to `insightsPath` and consumed by no `navigationDestination`, and
// its doc-comment described a soft-scroll contract that was never built. The
// Insights tab is a swipe pager driven by the container's local `selection`,
// so a `.insights(metric:)` deep link now routes through
// `AppRouter.pendingInsightsMetricSlug` (mapped onto `selection` in
// `InsightsContainerScreen`) rather than a `NavigationPath` push.

/// Typed Meds-stack deep-link payload (id + focus). `public` so
/// `Focus` can be a default-argument value in the
/// `public MedicationDetailScreen.init(...focus:)` signature.
public struct MedicationDetailRoute: Hashable {
    /// Where a med-detail deep link should land the operator.
    public enum Focus: String, Hashable {
        case overview
        case history
        /// An in-app compliance-bar tap. Pre-expands the Verlauf disclosure
        /// (so the history is one tap closer) but does NOT auto-scroll the page;
        /// the screen still opens at the top. Only `.history` (genuine reminder /
        /// URL deep links) scrolls down to the Verlauf anchor.
        case compliance
    }

    let id: String
    let focus: Focus

    public init(id: String, focus: Focus = .overview) {
        self.id = id
        self.focus = focus
    }
}

struct PersonalRecordRoute: Hashable {
    let id: String
}

/// #42 (v1.27.6) — typed `morePath` payload for the mental-health check-in
/// surface (`MentalWellbeingScreen`). Pushed by
/// ``AppRouter/requestMentalWellbeingCheckIn()`` when a screening reminder
/// (`PHQ9_SCORE` / `GAD7_SCORE` / `WHO5_SCORE`) is actioned, so a derived
/// screening score routes to the self-check instead of a numeric capture form.
/// Resolved by a sibling `.navigationDestination(for:)` in `MoreScreen` (the
/// same mechanism as `PersonalRecordRoute` / `SettingsRoute`). Carries no
/// payload — the screen opens at its instrument chooser.
struct MentalWellbeingRoute: Hashable {}

/// **Typed `morePath` payload for the per-kind values table
/// (`MeasurementListScreen`).**
///
/// The screen already existed and was reachable by hand (Mehr → Messwerte →
/// row), but only ever as an inline `NavigationLink` destination — there was no
/// route the router could push. That is why
/// ``AppRouter/selectInsightsMetric(_:)`` had nowhere to go when a `MetricKind`
/// carried no Insights slug, and simply logged instead. Resolved by a sibling
/// `.navigationDestination(for:)` in `MoreScreen`.
struct MeasurementListRoute: Hashable {
    let kind: MetricKind
}
