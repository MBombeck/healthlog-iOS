import SwiftUI

/// **What was entered and is not on the server** (#390): doses, readings
/// and moods with their value, their time and the reason. Each is sent again
/// or discarded on its own; discarding has a way back, and nothing goes out or
/// away without a choice. Reached from the notice on Home and from Sync
/// Diagnostics.
struct UnsentEntriesScreen: View {
    @Environment(SyncStateStore.self) private var syncState
    @Environment(MedicationsStore.self) private var medications
    @Environment(\.appContainer) private var container
    @Environment(\.unitPreferences) private var units
    @State private var isSending = false

    var body: some View {
        let entries = syncState.unsentEntries
        List {
            if entries.isEmpty {
                Section {
                    HLEmptyState(icon: "checkmark.icloud", title: "sync.unsent.empty")
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(entries) { row($0) }
                } footer: {
                    Text("settings.hkdiag.held_subtitle")
                }
                .hlFormRowSurface()
                if entries.count > 1 {
                    Section {
                        HLSettingsActionRow(icon: "arrow.clockwise", title: "sync.unsent.sendAll", presents: .confirm) {
                            send(entries.map(\.id))
                        }
                        .accessibilityIdentifier("sync.unsent.sendAll")
                    }
                    .hlFormRowSurface()
                }
            }
        }
        .disabled(isSending)
        .hlPageMargins()
        .navigationTitle("settings.hkdiag.held_title")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ entry: UnsentEntry) -> some View {
        let discard = HLDeleteAction.undoable(word: "daily.action.discard") { await discard(entry) }
        return Menu {
            Button("settings.hkdiag.held_resend", systemImage: "arrow.clockwise") { send([entry.id]) }
            HLDeleteMenuItem(discard)
        } label: {
            HLRow(
                title: Self.title(entry) { id in medications.medications.first { $0.id == id }?.name },
                detail: HLRowDetail.text(Self.detail(entry, units: units)),
                accessory: .menu
            )
        }
        .hlSwipeDelete(discard)
        .accessibilityIdentifier("sync.unsent.row")
    }

    static func title(_ entry: UnsentEntry, medicationName: (String) -> String?) -> Text {
        switch entry.content {
        case let .dose(medicationId, _): medicationName(medicationId).map { Text(verbatim: $0) } ?? Text("Medication")
        case let .reading(reading): Text(reading.kind.descriptor.title)
        case .mood: Text("Mood")
        }
    }

    /// The value, when it was, and why it is not saved.
    static func detail(_ entry: UnsentEntry, units: UnitPreferences) -> [String?] {
        let value: String? = switch entry.content {
        case .dose: nil
        case let .reading(reading): MeasurementChronoModel.formattedValue(reading, units: units)
        case let .mood(mood): MoodCopy.levelLabel(mood.score)
        }
        return [value, HLDateFormat.dateTime(entry.at), words(entry.reason)]
    }

    static func words(_ reason: UnsentEntry.Reason) -> String {
        switch reason {
        case .retriesSpent: String(localized: "settings.hkdiag.held_reason_budget")
        case .waitedTooLong: String(localized: "settings.hkdiag.held_reason_unconfirmed")
        case .timeTaken: String(localized: "sync.unsent.timeTaken")
        case let .refused(status): String(localized: "settings.hkdiag.held_reason_refused \(status)")
        case .unreadable: String(localized: "med.action_not_saved.title")
        }
    }

    private func send(_ ids: [UUID]) {
        guard let container, !isSending else { return }
        Task {
            isSending = true
            try? await container.outbox.resendUnsent(ids)
            await container.outboxReplay.runOnce()
            isSending = false
        }
    }

    private func discard(_ entry: UnsentEntry) async {
        guard let container, let gone = try? await container.outbox.discardUnsent(entry.id), !gone.isEmpty else { return }
        let outbox = container.outbox
        container.undoCoordinator.enqueue(message: Self.discarded(entry)) { try? await outbox.restore(gone) }
    }

    static func discarded(_ entry: UnsentEntry) -> String {
        switch entry.content {
        case .dose: String(localized: "undo.medication.intake.deleted")
        case .reading: String(localized: "undo.measurement.removed")
        case .mood: String(localized: "undo.mood.removed")
        }
    }
}
