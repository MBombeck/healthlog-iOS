import SwiftUI

/// **The top of Home**: the ask card and the score row against a server that
/// lists `daily.asks` (server 1.50, #203), the morning read or the hero
/// exactly as before against every other one.
struct TodayTopHost: View {
    let onOpenVorsorge: () -> Void
    let onShowIntakes: () -> Void
    var isShortWindow = false

    @Environment(DashboardLayoutStore.self) private var layoutStore
    /// The server's feature keys, so the block follows the contract the
    /// moment the version answer arrives.
    /// Through ``ObservedDefaultsString``, not `@AppStorage`: the dotted key
    /// ran this view on every write to the user defaults.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    var body: some View {
        if TodayHomeD.isOn(featureKeys: featureKeys) {
            // The switch in the layout settings hides the score row only:
            // an ask shows whenever something asks.
            TodayAsksHost(onOpenVorsorge: onOpenVorsorge, onShowIntakes: onShowIntakes)
            if layoutStore.todayCardVisible {
                TodayScoreRowHost()
            }
            // Without the key: "Show the top card" off takes the whole
            // block away, the morning read included; the tiles stay.
        } else if layoutStore.todayCardVisible {
            TodayHeroHost(
                onOpenVorsorge: onOpenVorsorge,
                onShowIntakes: onShowIntakes,
                isShortWindow: isShortWindow
            )
        }
    }
}

// MARK: - Asks

/// The ask card with its actions. Each action goes the way the app already
/// has for it; a write takes the row off the card at once and the digest is
/// read again when it went through.
struct TodayAsksHost: View {
    let onOpenVorsorge: () -> Void
    let onShowIntakes: () -> Void

    @Environment(DailyDigestStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(MeasurementRemindersStore.self) private var remindersStore
    @Environment(MedicationsStore.self) private var medicationsStore
    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL
    /// The `sleep_rating` ask whose faces are open (#236).
    @State private var ratingAsk: DailyAsk?
    /// The `bp_week_offer` ask whose start sheet is open (#308).
    @State private var weekAsk: DailyAsk?

    var body: some View {
        TodayAsksCard(asks: store.shownAsks.map { TodayAskRoute.offered($0, canSnooze: canSnooze) }, onAction: perform)
            .sheet(item: $ratingAsk) { ask in
                SleepRatingAskSheet { level in await rateSleep(ask, level) }
            }
            .sheet(item: $weekAsk) { ask in
                BloodPressureWeekStartSheet { start, key in await startWeek(ask, start, key) }
            }
    }

    private func perform(_ ask: DailyAsk, _ action: DailyPriorityItem.Action) {
        let route = TodayAskRoute.resolve(action, of: ask)
        switch route {
        case .takeDose:
            // The intake sheet is the app's one way to take a dose; the
            // digest is read again when today's doses change.
            onShowIntakes()
        case let .snoozeDose(medicationId):
            Task { await store.settleAsk(itemKey: ask.itemKey) { await snooze(medicationId: medicationId) } }
        case let .later(dismissKey):
            Task { await store.askLater(itemKey: ask.itemKey, dismissKey: dismissKey) }
        case .relayYes, .relayNo, .noticeLater:
            // The server takes the admin's answers from a browser session
            // only (and sends no such ask to the app): the admin page, where
            // the app has always sent the admin for the relay question.
            open(path: TodayAskRoute.adminPath)
        case let .web(path):
            open(path: path)
        case let .navigate(destination):
            store.noteAskOpened()
            TodayHeroActionPerformer(
                router: router,
                remindersStore: remindersStore,
                store: store,
                onOpenVorsorge: onOpenVorsorge,
                onShowIntakes: onShowIntakes
            )
            .perform(destination, railKind: ask.kind)
        case .emergencyWallet:
            store.noteAskOpened()
            Task { await addEmergencyCardToWallet() }
        case .rateSleep:
            ratingAsk = ask
        case .startBloodPressureWeek:
            weekAsk = ask
        case .none:
            break
        }
    }

    /// Last night's rating from the ask's sheet. The row stays under the
    /// sheet while the rating is on its way (the card, and with it the
    /// sheet, would go with the last row); once it landed the sheet closes,
    /// the row leaves and the digest is read again, which no longer carries
    /// the ask. `nil` when it landed.
    private func rateSleep(_ ask: DailyAsk, _ level: SleepRatingLevel) async -> SleepRatingSaveFailure? {
        guard let repository = container?.sleepNightRepo else { return .other }
        return await SleepRatingAsk.rate(
            ask,
            level,
            save: { try await repository.rate(dayKey: $0, rating: $1) },
            settled: { Task { await store.settleAsk(itemKey: ask.itemKey) { true } } }
        )
    }

    /// The week from the offer's sheet: once it runs the row leaves and the
    /// blood pressure page opens, where the week now stands.
    private func startWeek(_ ask: DailyAsk, _ start: BloodPressureWeekStart, _ key: IdempotencyKey) async -> BloodPressureWeekStartResult {
        guard let api = container?.api else { return .failed }
        let result = await BloodPressureWeekModel()
            .start(start, idempotencyKey: key, with: BloodPressureWeekRepository(api: api))
        guard result == .runs else { return result }
        Task { await store.settleAsk(itemKey: ask.itemKey) { true } }
        router.selectInsightsMetric(.bloodPressure)
        return .runs
    }

    /// The emergency card's "Add", as the "ready for Wallet" push does it
    /// (``EmergencyWalletStore/readyPushTapped()``): a live pass opens
    /// PassKit's add sheet on the Wallet card, an installed one opens in
    /// Wallet, anything else shows the card under About me as it stands.
    private func addEmergencyCardToWallet() async {
        let outcome = await container?.emergencyWalletStore.readyPushTapped() ?? .openCard
        switch outcome {
        case .addSheet, .openCard:
            router.apply(.aboutMe, isAuthenticated: true)
        case let .viewInWallet(url):
            if let url = url ?? URL(string: "shoebox://") { openURL(url) }
        }
    }

    /// Whether the dose a snooze would mean can hold one; a medication not
    /// read yet keeps its button.
    private func canSnooze(medicationId: String) -> Bool {
        guard let medication = medicationsStore.medications.first(where: { $0.id == medicationId }),
              let dose = medicationsStore.tapDose(for: medication).recorded else { return true }
        return MedicationDetailDoseActions.canSnooze(dose)
    }

    /// The medication's own snooze, as its detail page sends it: today's
    /// open dose of the medication, marked `snoozed`.
    private func snooze(medicationId: String) async -> Bool {
        guard let medication = medicationsStore.medications.first(where: { $0.id == medicationId }),
              let dose = medicationsStore.tapDose(for: medication).recorded,
              // A snooze needs a row of the server to hold it.
              MedicationDetailDoseActions.canSnooze(dose) else { return false }
        return await medicationsStore.markIntakeQuick(intakeId: dose.id, status: .snoozed).didLand
    }

    private func open(path: String) {
        guard let url = TodayAsksPresentation.webURL(path, server: container?.environment.baseURL) else { return }
        store.noteAskOpened()
        openURL(url)
    }
}

// MARK: - Scores

/// The score row with its states: the row's footprint while the first read
/// is in flight, the retry card when the digest failed, the tiles otherwise.
/// A tap opens the score's own detail, the page every score shares.
struct TodayScoreRowHost: View {
    @Environment(DailyDigestStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(DerivedInsightsStore.self) private var derivedStore
    @Environment(\.appContainer) private var container
    @State private var detail: InsightsScoreCardDetail?

    var body: some View {
        content
            .sheet(item: $detail) { detail in
                InsightsScoreDetailRoute(
                    detail: detail,
                    onSelectMetric: { router.selectInsightsMetric($0) },
                    onSelectMood: { router.selectInsightsSpecial(.mood) }
                )
            }
    }

    @ViewBuilder
    private var content: some View {
        // The health score and the scores of the night come from two reads.
        // The row waits for both the first time, so it stands whole and in
        // its order at once.
        if !store.hasLoadedOnce || (store.digest == nil && store.isLoading) {
            TodayScoreRowSkeleton()
        } else if store.digest == nil, store.error != nil {
            TodayHeroHost.retryCard { Task { await store.refresh() } }
        } else {
            TodayTimedScoreRow(
                tiles: TodayScoreRowPresentation.tiles(
                    digest: store.digest,
                    morning: store.morning,
                    isModuleEnabled: { container?.moduleGate.isEnabled($0) ?? true }
                ),
                onOpen: open
            )
        }
    }

    private func open(_ tile: TodayScoreTile) {
        TodayScoreDetail.open(tile.id, store: derivedStore, router: router) { detail = $0 }
    }
}

// MARK: - Reads

/// Keeps the digest behind the top of Home current: the ask card with
/// `daily.asks`, the hero or the morning read without it. Either draws
/// nothing on some days, so the reads cannot hang on it: this sits on the
/// page. Without the key and with the top card switched off nothing is read.
struct TodayHomeDReads: ViewModifier {
    @Environment(DailyDigestStore.self) private var store
    @Environment(MedicationsStore.self) private var medicationsStore
    @Environment(DashboardLayoutStore.self) private var layoutStore
    /// Through ``ObservedDefaultsString``, not `@AppStorage`: the dotted key
    /// ran this view on every write to the user defaults.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    private var isOn: Bool {
        TodayHomeD.isOn(featureKeys: featureKeys)
    }

    /// Whether anything at the top of Home shows the digest.
    nonisolated static func readsDigest(isOn: Bool, topCardVisible: Bool) -> Bool {
        isOn || topCardVisible
    }

    func body(content: Content) -> some View {
        let reads = Self.readsDigest(isOn: isOn, topCardVisible: layoutStore.todayCardVisible)
        content
            .task(id: reads) {
                guard reads else { return }
                // Re-reads after a profile-day change or once the last read
                // aged (single-flighted).
                await store.refreshIfStale()
                // Midnight while the screen is open: the store checks the
                // profile day itself, so a device-zone event is only a nudge.
                for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                    await store.refreshIfStale()
                }
            }
            // Back from where an ask led: its row may be answered now.
            .onAppear {
                guard isOn else { return }
                Task { await store.reloadIfAskWasOpened() }
            }
            // A dose taken or skipped answers its ask.
            .onChange(of: DashboardIntakeSignature(medicationsStore)) { old, new in
                guard isOn, DashboardIntakeSignature.shouldRefreshSummary(from: old, to: new) else { return }
                Task { await store.reloadAfterCapabilityChange() }
            }
    }
}
