import Observation
import SwiftUI

/// **The schedules of a medication with more than one rhythm** (#283).
///
/// One row per schedule with its rhythm and times. A tap opens it, "Weiterer
/// Zeitplan" adds one. The rows are read from the server when the editor
/// opens, because the write replaces all of them (``MedicationPlanRows``);
/// until then, and without a connection, they stand here to be read.
///
/// A row is saved on its own page and applies at once, before the rest of the
/// form: the sheet never rebuilds these rows itself.
struct MedicationPlanRowsSection: View {
    let medication: Medication
    var onChanged: () -> Void = {}

    @Environment(MedicationsStore.self) private var store
    @State private var model = MedicationPlanRowsModel()

    var body: some View {
        Section {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                row(index, entry)
            }
            if model.isEditable {
                HLRowTitle("med.plan.add")
                    .hlRowLink(inList: true) { page(.add) }
                    .accessibilityIdentifier("med.plan.add")
            }
        } header: {
            HLSectionHeader("med.schedule.cadence.section")
        } footer: {
            if model.isUnavailable {
                Text("med.plan.offline")
                    .hlText(.note)
            }
        }
        .hlFormRowSurface()
        .task(id: medication.id) { await model.load(medication.id, store: store) }
    }

    /// The rows as the server has them now, else as the app knows them.
    private var entries: [ScheduleEntry] {
        model.plan?.rows.map { ScheduleEntry.fromDTO($0, oneShot: false) } ?? medication.displaySchedule.entries
    }

    @ViewBuilder
    private func row(_ index: Int, _ entry: ScheduleEntry) -> some View {
        let label = HLRowLayout(
            title: Text(verbatim: MedicationScheduleRows.title(entry, index: index)),
            subtitle: MedicationScheduleRows.detail(entry).map { Text(verbatim: $0) },
            indicator: .hidden
        )
        .accessibilityElement(children: .combine)
        if model.isEditable, entry.cadence != .asNeeded {
            label
                .hlRowLink(inList: true) { page(.row(index)) }
                .accessibilityIdentifier("med.plan.row.\(index)")
        } else {
            label
        }
    }

    private func page(_ target: MedicationPlanRowPage.Target) -> some View {
        MedicationPlanRowPage(target: target, model: model, onChanged: onChanged)
    }
}

/// The rows while the editor is open, and the writes on them.
@MainActor
@Observable
final class MedicationPlanRowsModel {
    private(set) var plan: MedicationPlanRows?
    private(set) var isUnavailable = false
    private(set) var isWorking = false

    @ObservationIgnored private var store: MedicationsStore?
    @ObservationIgnored private var medicationID: String?

    var isEditable: Bool {
        plan?.canBeReplaced == true
    }

    func load(_ medicationID: String, store: MedicationsStore) async {
        self.store = store
        self.medicationID = medicationID
        do {
            plan = try await store.planRows(id: medicationID)
            isUnavailable = plan?.canBeReplaced != true
        } catch is CancellationError {
            return
        } catch HLError.canceled {
            return
        } catch {
            isUnavailable = plan == nil
        }
    }

    /// Writes one change over the rows the person saw. `nil` once it is stored,
    /// else the sentence for the page.
    func write(_ change: MedicationPlanChange) async -> String? {
        guard let store, let plan, !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        do {
            self.plan = try await store.replacePlan(plan.applying(change), over: plan)
            return nil
        } catch let refusal as MedicationPlanRows.Refusal {
            return Self.sentence(refusal)
        } catch {
            // Changed elsewhere: the page shows the rows as they are now.
            if case .writeConflictUnresolved? = error as? HLError, let medicationID {
                self.plan = try? await store.planRows(id: medicationID)
            }
            return Self.sentence(error)
        }
    }

    nonisolated static func sentence(_ refusal: MedicationPlanRows.Refusal) -> String {
        switch refusal {
        case .clash: String(localized: "med.plan.error.clash")
        case .incomplete, .lastRow: HLError.notPersisted("plan").userFacingDescription
        }
    }

    /// A lost connection reads "not saved": nothing here is sent later.
    nonisolated static func sentence(_ error: any Error) -> String {
        switch error as? HLError {
        case nil, .network, .offline, .canceled, .idempotencyReplayInFlight:
            HLError.notPersisted("plan").userFacingDescription
        case let error?:
            error.userFacingDescription
        }
    }
}
