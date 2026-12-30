import SwiftUI

/// **The plans a medication had before** (#283), a plain list under the
/// courses: the times, and from when to when they held. Nothing to tap; the
/// plan in force stands at the top of the page. Absent while there is none.
struct MedicationPlanHistoryCard: View {
    let history: MedicationPlanHistory

    var body: some View {
        if !history.revisions.isEmpty {
            HLCard("med.plan.history.title") {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    ForEach(history.revisions) { revision in
                        HLRowLayout(
                            title: Text(verbatim: MedicationPlanHistoryText.times(revision)),
                            subtitle: Text(verbatim: MedicationPlanHistoryText.span(revision)),
                            indicator: .hidden
                        )
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("med.plan.history")
        }
    }
}
