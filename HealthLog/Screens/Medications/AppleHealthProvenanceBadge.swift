import SwiftUI

/// **The small "aus Apple Health" provenance mark.**
///
/// Rendered on a medication that is a read-only mirror of an Apple Health
/// (HealthKit) medication. Signals WHY the manual dose-logging controls are
/// absent on that card: the doses are owned by Apple Health (source-exclusive),
/// so logging here would double-count. Purely presentational.
struct AppleHealthProvenanceBadge: View {
    var body: some View {
        // The same mark as the others on the card, so they stand equally tall.
        HLBadge(String(localized: "medications.appleHealth.provenance"), icon: "heart.text.square.fill")
    }
}

/// **The quiet note on a mirrored medication without a plan** (HealthLog
/// #1865). Apple Health shares the medication and its doses, not the schedule,
/// so the note says the plan is set up once here. It stands where an
/// as-needed card says "As needed", so the card keeps its anatomy and is never
/// called as needed. `setUp` adds the way to the editor's plan; the list card
/// passes none, its whole card already opens the page that has it.
struct AppleHealthScheduleHint: View {
    let medicationId: String
    var setUp: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            // The quiet line of missing data inside a card.
            HLEmptyNote("medications.appleHealth.scheduleHint")
                .accessibilityIdentifier("medications.appleHealth.scheduleHint.\(medicationId)")
            if let setUp {
                HLLinkButton("medications.appleHealth.scheduleHint.setUp", alignment: .leading, action: setUp)
                    .accessibilityIdentifier("medications.appleHealth.scheduleHint.setUp")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
