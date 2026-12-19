import SwiftUI

/// **The menu in the bar of the medication page** (server 1.50.0, #205).
///
/// The pencil alone became a menu: Edit, then pause or resume and end, the
/// actions of the edit sheet's lifecycle section. Both surfaces read
/// ``MedicationLifecycleAction``, so the offer, the words, the store write
/// and the question before "End" are the same on either way.
extension MedicationDetailScreen {
    var lifecycleMenu: HLTabHeaderActions {
        [
            .more(identifier: "MedicationDetail.menu") {
                Button(HLControlWord.edit.key, systemImage: "pencil") {
                    editing = MedicationEditRequest(medication: store.medication)
                }
                .accessibilityIdentifier("MedicationDetail.menu.edit")
                ForEach(MedicationLifecycleAction.offered(for: store.medication)) { action in
                    Button(action.title, systemImage: action.icon) {
                        if action.asksFirst {
                            showEndConfirm = true
                        } else {
                            runLifecycle(action)
                        }
                    }
                    .disabled(isRunningLifecycle)
                    .accessibilityIdentifier("MedicationDetail.menu.\(action.rawValue)")
                }
            }
        ]
    }

    /// Runs the action through the list store, as the sheet does, then
    /// shows the row the server answered. A refusal stands in the page's
    /// banner.
    func runLifecycle(_ action: MedicationLifecycleAction) {
        guard !isRunningLifecycle else { return }
        isRunningLifecycle = true
        lifecycleError = nil
        Task {
            defer { isRunningLifecycle = false }
            switch await action.run(on: medicationsStore, medicationID: store.medication.id) {
            case .success, .queued:
                await reloadAfterWrite()
            case let .failed(error):
                lifecycleError = error
            }
        }
    }

    /// After an edit or a lifecycle action: refresh the list, swap the
    /// medication into the detail store (hero, plan, badges in place), then
    /// read the intake and compliance data again.
    func reloadAfterWrite() async {
        let medicationID = store.medication.id
        await medicationsStore.load(force: true)
        if let updated = medicationsStore.medications.first(where: { $0.id == medicationID }) {
            store.updateMedication(updated)
        }
        await store.load()
    }
}
