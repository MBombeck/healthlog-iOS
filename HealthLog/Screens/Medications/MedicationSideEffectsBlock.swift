import SwiftUI

/// The side effects of a medication outside the GLP-1 stack: the same
/// logbook with its own add sheet (#302).
struct MedicationSideEffectsBlock: View {
    let store: SideEffectsLogbookStore
    let medication: Medication

    @State private var isAdding = false

    var body: some View {
        SideEffectsLogbookSection(store: store) { isAdding = true }
            .sheet(isPresented: $isAdding) {
                SideEffectLogSheet(categories: SideEffectKind.Category.offered(for: medication)) { loggedAt, kind, severity, note in
                    await store.log(loggedAt: loggedAt, kind: kind, severity: severity, note: note)
                }
            }
    }
}
