import Foundation

// MARK: - W1 Fix 3 — single ChartDetailStore factory

public extension AppContainer {
    /// Canonical `ChartDetailStore` constructor for every drill-in surface
    /// (Dashboard, Charts, Trends, Insights tiles).
    ///
    /// **Why this exists (W1 Fix 3).** The store was built at four call-sites
    /// that drifted: only the Dashboard threaded `liveTodayStepsProvider` +
    /// `preLoadHook`, so opening a `.steps` chart from Trends/Insights/Charts
    /// showed the *frozen* server snapshot for today's bar instead of the live
    /// HK total, and the AI-consent gate / HK pre-load wiring was re-spelled
    /// (and could silently fall out of sync) at each site. Routing all four
    /// through one factory means consent + pre-load + live-steps can never
    /// diverge by entry point again.
    ///
    /// The matched-geometry namespace stays a *screen-level* concern — it is a
    /// `ChartDetailScreen` parameter, not a store input, and only the Dashboard
    /// owns a namespace source — so it is wired at the call-site, not here.
    /// **The status family's client consent gate, coupled to `ai`.**
    ///
    /// Server v1.39 resolves consent for the per-metric status routes itself
    /// (`statusText` → `consent_required`, `text: null`), so once it has sent an
    /// `ai` block the client gate only duplicates it. A server without the block
    /// (< v1.39) keeps the client consent receipt as the deciding gate, exactly
    /// as in 1.0.3. The capability gate is read on every evaluation, so a later
    /// `/api/auth/me` load (or logout) takes effect without re-wiring.
    static func statusFamilyConsentGate(
        capabilities: AICapabilityGate,
        consentGate: @escaping @MainActor () -> Bool
    ) -> @MainActor () -> Bool {
        { [weak capabilities] in
            if capabilities?.reportsCapabilities == true { return true }
            return consentGate()
        }
    }

    func makeChartDetailStore(kind: MetricKind) -> ChartDetailStore {
        ChartDetailStore(
            kind: kind,
            measurementsRepo: measurementsRepo,
            insightsRepo: metricInsightsRepo,
            // Chart-detail "Befunde" respects the same AI-consent
            // gate as the Insights tab — on servers older than v1.39. A server
            // that reports `ai` resolves consent itself.
            consentGate: Self.statusFamilyConsentGate(capabilities: aiCapabilityGate, consentGate: makeAIConsentGate()),
            // Cumulative kinds (Steps) POST today's fresh
            // HK day-total before the series fan-out so the chart never paints
            // a stale day-total. `nil` for spot kinds keeps the round-trip
            // scoped.
            preLoadHook: makeChartDetailPreLoadHook(for: kind),
            // Resolve today's HK-direct step
            // total from the live store so the chart-detail today-bar + hero
            // can override the (frozen) server snapshot. Honored only for
            // `.steps` inside the store.
            liveTodayStepsProvider: { [weak self] in self?.liveHealthKitTodayStore.todayStepCount },
            // User height (cm) from the server profile, for the
            // derived `.bmi` series (BMI = weight_kg / height_m²). Read live so a
            // later settings hydration is honoured; only consulted for `.bmi`.
            heightCmProvider: { [weak self] in self?.settingsStore.profile?.heightCm },
            // HealthLog#1976 — the BMI page's latest reading is the server's,
            // the same one the Home card shows. Only consulted for `.bmi`.
            serverBMIProvider: kind == .bmi ? makeServerBMIProvider() : nil
        )
    }

    /// The server's latest BMI from the targets row and the summary card,
    /// read live from the two stores (HealthLog#1976).
    private func makeServerBMIProvider() -> @MainActor () -> ChartDetailStore.ServerLatestReading? {
        { [weak self] in
            guard let self else { return nil }
            return ChartDetailStore.serverBMILatest(
                targets: serverStatsStores.insightsTargets.response,
                summary: dashboardStore.summary
            )
        }
    }

    /// Point the medications store's due-derive at the server-
    /// profile IANA timezone. Read live via a provider so a later SWR profile
    /// emission is honoured without re-wiring; falls back to `.current` until the
    /// profile carries a valid zone. Lives here (not the composition-root file)
    /// to keep `AppContainer.swift` under the file_length gate.
    static func wireMedicationDueTimeZone(
        medicationsStore: MedicationsStore,
        dashboardStore: DashboardStore,
        dailyBriefingStore: DailyBriefingStore,
        settingsStore: SettingsStore,
        measurementsRepo: MeasurementsRepository,
        profileTimeZoneBox: ProfileTimeZoneBox
    ) {
        let resolve: () -> TimeZone = { [weak settingsStore] in
            settingsStore?.resolvedProfileTimeZone ?? .current
        }
        medicationsStore.profileTimeZoneProvider = resolve
        // v0.14.8 INV-home-compliance-slot — anchor the `.dashboardSummary` SWR
        // key on the SAME profile zone so the Home compliance ring's cache rolls
        // over at the same midnight the medication "today" bucket does. Without
        // this the day-N `summary.compliance` snapshot would be SWR-served on
        // day N+1 and render a phantom "2 von 2 genommen".
        dashboardStore.profileTimeZoneProvider = resolve

        // Bridge the SAME profile zone to the off-main-actor
        // `MeasurementsRepository` so its `.dashboardSummary` write-invalidation
        // day-key matches the day-key `DashboardStore` READS. The repo's provider
        // is `@Sendable`, so it reads the lock-protected box rather than reaching
        // into the `@MainActor` `SettingsStore`. Seed the box from the profile
        // and keep it fresh on every profile-timezone change.
        //
        // Audit B-7 (fix round 1) — `updateIfResolved`, not `update`. This runs
        // inside `AppContainer.init`, where `settingsStore.profile` is still
        // `nil` and `resolvedProfileTimeZone` answers `.current`; pushing that
        // overwrote the box's mirrored seed AND the mirror itself with the
        // device zone on every launch, which is exactly the background-wake path
        // the mirror was added for. The change closure below stays unconditional
        // — a `profile.didSet` is a genuine server statement.
        profileTimeZoneBox.updateIfResolved(settingsStore.profile?.timezone)
        settingsStore.onProfileTimeZoneChange = { [weak profileTimeZoneBox] zone in
            profileTimeZoneBox?.update(zone)
        }
        // BH-final-diff M4 — anchor the Daily Briefing day-key on the SAME profile
        // zone (via the Sendable box) so the cached briefing rolls over at the
        // profile midnight, consistent with dashboard/compliance. Reading the box
        // keeps the provider `@Sendable` (no `@MainActor` SettingsStore capture).
        dailyBriefingStore.profileTimeZoneProvider = { [profileTimeZoneBox] in
            profileTimeZoneBox.current
        }
        Task {
            await measurementsRepo.setProfileTimeZoneProvider { [profileTimeZoneBox] in
                profileTimeZoneBox.current
            }
        }
    }

    /// Pre-load hook for `makeChartDetailStore(kind:)` — POSTs today's fresh HK
    /// day-total for cumulative kinds before the store's `series`/`recent`
    /// fan-out reads the server, `nil` for spot kinds. Explicitly-typed (not an
    /// inline ternary) to keep the Swift 6 closure-Sendable inference happy.
    private func makeChartDetailPreLoadHook(for kind: MetricKind) -> (@Sendable () async -> Void)? {
        guard kind.isCumulative else { return nil }
        return { [weak self] in
            await self?.refreshHealthKitDailyStatsForToday()
        }
    }
}
