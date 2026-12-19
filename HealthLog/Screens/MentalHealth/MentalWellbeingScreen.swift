import SwiftUI

/// Opt-in mental-health self-checks beside mood tracking.
///
/// The overview holds four neutral instrument cards: when each was last
/// filled in and, where a preventive-care reminder exists for it, when it is
/// due next; "Ausfüllen" and "Verlauf". "Ausfüllen" opens the start page,
/// then one question per page, then the result with its trend. All of it
/// stays inside this page and is left by the cross at the leading edge (with
/// a question first while answers would be lost); the history is pushed
/// onto the same stack.
struct MentalWellbeingScreen: View {
    @Environment(\.appContainer) private var container
    /// Behind the chosen page of the regular detail this page adds nothing
    /// to the one bar the detail has.
    @Environment(\.hlShellPlaceIsFront) private var isFront

    @State private var store: MentalHealthStore?
    @State private var showAbortConfirm = false
    @State private var historyInstrument: MentalHealthInstrument?

    private var phase: MentalHealthStore.Phase {
        store?.phase ?? .choose
    }

    var body: some View {
        HLPage {
            // The landing heads itself as a sidebar tab; a check-in and its
            // result keep the inline title that names the instrument.
            if phase == .choose {
                SectionRootHeader("more.mentalWellbeing.title")
            }
            if let store {
                switch store.phase {
                case .choose:
                    chooseSection(store: store)
                case .form:
                    if store.isOnIntro {
                        MentalWellbeingIntro(store: store)
                    } else {
                        MentalWellbeingForm(store: store)
                    }
                case .result:
                    MentalWellbeingResult(store: store, onOpenHistory: { openHistory($0, store: store) })
                }
                if store.phase == .choose {
                    HLSyncStatusFooter(screenLoading: store.isLoading)
                }
            }
        }
        .hlSectionRootTitle(navigationTitle, headsItself: phase == .choose)
        .navigationBarBackButtonHidden(phase != .choose)
        .toolbar { flowToolbar }
        .hlConfirmDestructive(
            Text("mentalHealth.abort.confirm.title"),
            isPresented: $showAbortConfirm,
            message: Text("mentalHealth.abort.confirm.message"),
            confirm: Text("mentalHealth.abort.confirm.discard"),
            cancel: Text("mentalHealth.abort.confirm.keep"),
            action: {
                store?.backToChoose()
            }
        )
        .navigationDestination(item: $historyInstrument) { instrument in
            if let store {
                MentalHealthInstrumentHistoryPage(instrument: instrument, store: store)
            }
        }
        // G5 (decision E5, 2026-08-22) — the „i" popover is gone, ersatzlos.
        // The WHO-5 / SCI attribution it carried stands on the start page and
        // under the result (``MentalWellbeingAttribution``), on the
        // instrument it belongs to;
        // `MentalWellbeingConsistencyTests.attributionSurvivesInTheDetailSheet`
        // keeps that sentence true.
        .hlRefresh(in: .list) { await store?.load() }
        .task { await onAppear() }
        // The due line reads the preventive-care reminders Home loads; this
        // load is cache-first and asks the server only once they are stale.
        .task { await container?.measurementRemindersStore.load() }
    }

    /// While a check-in or its result is open the page is named after the
    /// instrument; otherwise after the area.
    private var navigationTitle: Text {
        if let store, store.phase != .choose {
            return Text(LocalizedStringKey(Self.instrumentTitleKey(store.activeInstrument)))
        }
        return Text("more.mentalWellbeing.title")
    }

    /// The catalogue key of an instrument's name, built as a whole string so
    /// it is not looked up as a format.
    nonisolated static func instrumentTitleKey(_ instrument: MentalHealthInstrument) -> String {
        "mentalHealth.instrument.\(instrument.keySegment)"
    }

    @ToolbarContentBuilder private var flowToolbar: some ToolbarContent {
        if isFront, let store, store.phase == .form {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    if store.hasAnswers {
                        showAbortConfirm = true
                    } else {
                        store.backToChoose()
                    }
                } label: {
                    // The check-in is a step inside the page, not a page of its
                    // own: it is left like a form, with the cross, and asks
                    // first once answers would be lost.
                    Label(HLControlWord.cancel.key, systemImage: "xmark")
                }
                .accessibilityIdentifier("mentalHealth.abort")
            }
        }
        if isFront, let store, store.phase == .result {
            ToolbarItem(placement: .topBarLeading) {
                // The result closes with the same cross the check-in had,
                // in the same place; nothing is lost, so it asks nothing and
                // leads back to the overview, where another check-in starts.
                // (A trailing "Fertig" would be the only free trailing item of
                // a pushed page; that place belongs to `hlPageActions`.)
                Button(HLControlWord.close.key, systemImage: "xmark", action: store.backToChoose)
                    .accessibilityIdentifier("mentalHealth.result.done")
            }
        }
    }

    /// The header used to open with `mentalHealth.pageTitle`, which is the
    /// same words as the navigation title („Seelisches Wohlbefinden") one line
    /// above it. The description paragraph under it is gone too; the
    /// four cards say what the screen offers.
    private func chooseSection(store: MentalHealthStore) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            HLSectionHeader("mentalHealth.choosePrompt", rank: .area)

            if store.isLoading, store.history.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .accessibilityLabel(Text("mentalHealth.history.chartTitle"))
            } else if store.lastError != nil, store.history.isEmpty {
                historyError {
                    await store.load()
                }
            } else {
                let reminders = container?.measurementRemindersStore.reminders ?? []
                ForEach(MentalHealthInstrument.allCases) { instrument in
                    MentalHealthInstrumentCard(
                        facts: MentalHealthStartFacts(
                            instrument: instrument,
                            last: store.history.first { $0.instrument == instrument },
                            reminders: reminders
                        ),
                        segment: instrument.keySegment,
                        onOpenHistory: { openHistory(instrument, store: store) },
                        onStart: { store.begin(instrument) }
                    )
                }
            }
        }
    }

    private func openHistory(_ instrument: MentalHealthInstrument, store: MentalHealthStore) {
        store.beginDetail(instrument)
        historyInstrument = instrument
    }

    private func historyError(retry: @escaping () async -> Void) -> some View {
        HLErrorState("mentalHealth.historyLoadErrorHint", retry: retry)
    }

    private func onAppear() async {
        if store == nil {
            store = container?.mentalHealthStore
        }
        await store?.load()
    }
}

/// What stands in front of a new check-in, on its card (#211, web 1.50):
/// the instrument's name, what it asks and how many questions, when it was
/// last filled in, and when it is due next where a preventive-care reminder
/// for it exists. Never the last score or its band: seeing the previous
/// result right before answering pulls the new answers toward it. Past
/// results open only through "Verlauf".
struct MentalHealthStartFacts: Equatable {
    let titleKey: String
    /// Purpose and question count in one line ("Depressions-Screening, 9 Fragen").
    let purposeKey: String
    /// "Heute", "Gestern" or the date, as the preventive-care card says it;
    /// `nil` before the first check-in.
    let lastTaken: String?
    /// "Heute", "in 27 Tagen", "Überfällig seit 3 Tagen", as the
    /// preventive-care card says it; `nil` without a reminder. The app never
    /// makes up an interval of its own.
    let nextDue: String?
    /// Whether there is a past check-in to show behind "Verlauf".
    let hasHistory: Bool

    init(
        instrument: MentalHealthInstrument,
        last: MentalHealthAssessmentDTO?,
        reminders: [MeasurementReminderRow] = [],
        now: Date = .now,
        calendar: Calendar = ProfileDay.calendar()
    ) {
        titleKey = MentalWellbeingScreen.instrumentTitleKey(instrument)
        purposeKey = "mentalHealth.instrumentSub.\(instrument.keySegment)"
        lastTaken = last.flatMap { MentalHealthDateFormat.date($0.takenAt) }.map {
            VorsorgeCard.lastDoneDisplayText(lastSatisfiedAt: $0, now: now, calendar: calendar)
        }
        nextDue = Self.nextDueDate(for: instrument, in: reminders).map {
            VorsorgeCard.dueDisplayText(nextDueAt: $0, now: now, calendar: calendar)
        }
        hasHistory = last != nil
    }

    /// The earliest due date of the enabled screening reminders for this
    /// instrument (`PHQ9_SCORE` and so on), as the web's
    /// `useScreeningReminders` picks it. Vorsorge creates, changes and ticks
    /// these off; the card only reads along.
    nonisolated static func nextDueDate(
        for instrument: MentalHealthInstrument,
        in reminders: [MeasurementReminderRow]
    ) -> Date? {
        reminders
            .filter { $0.enabled && VorsorgeCard.mentalHealthInstrument(forServerType: $0.measurementType) == instrument }
            .compactMap(\.nextDueAt)
            .min()
    }
}

/// Neutral card per instrument, in the grammar of the preventive-care and
/// medication cards: its name, what it asks and how many questions, the fact
/// lines "Zuletzt ausgefüllt" and "Nächste Fälligkeit", then "Ausfüllen" and
/// "Verlauf". A tap on the card opens the history, as a tap on a
/// preventive-care card opens its detail. The card shows no score and no
/// band (#211).
private struct MentalHealthInstrumentCard: View {
    let facts: MentalHealthStartFacts
    let segment: String
    let onOpenHistory: () -> Void
    let onStart: () -> Void

    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                if facts.hasHistory {
                    // Head and facts are one tap target, the way the
                    // preventive-care card's body is (`MeasurementRemindersScreen`).
                    Button(action: onOpenHistory) {
                        head
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.hlRow)
                    .accessibilityHint(Text("mentalHealth.card.history"))
                    .accessibilityIdentifier("mentalHealth.card.\(segment)")
                } else {
                    // Nothing to open yet: the card shows its title and its
                    // action, no placeholder lines.
                    head
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("mentalHealth.card.\(segment)")
                }
                HLTileActions(actions)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            VStack(alignment: .leading, spacing: HLSpace.xs) {
                Text(LocalizedStringKey(facts.titleKey))
                    .hlText(.objectName)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(LocalizedStringKey(facts.purposeKey))
                    .hlText(.pageSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if facts.lastTaken != nil || facts.nextDue != nil {
                HLFactGroup {
                    if let lastTaken = facts.lastTaken {
                        HLFactRow("mentalHealth.card.lastTaken", value: lastTaken)
                    }
                    if let nextDue = facts.nextDue {
                        HLFactRow("vorsorge.card.nextDue", value: nextDue)
                    }
                }
            }
        }
    }

    /// The same tile actions as the preventive-care and medication cards.
    private var actions: [HLTileAction.Item] {
        var items = [
            HLTileAction.Item("mentalHealth.card.fill", identifier: "mentalHealth.choose.\(segment)", action: onStart)
        ]
        if facts.hasHistory {
            items.append(HLTileAction.Item(
                "mentalHealth.card.history",
                identifier: "mentalHealth.history.\(segment)",
                action: onOpenHistory
            ))
        }
        return items
    }
}
