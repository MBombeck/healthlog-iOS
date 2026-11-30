import Foundation
@testable import HealthLog
import Testing

/// K7: every family of the next-dose widget renders one decision, and that
/// decision reads the resolved-dose ledger.
@Suite("Next dose presentation")
struct NextDosePresentationTests {
    private let slot = Date(timeIntervalSince1970: 1_800_000_000)

    private var generatedAt: Date {
        slot.addingTimeInterval(-3600)
    }

    private var dose: WidgetSnapshot.NextDose {
        WidgetSnapshot.NextDose(
            medicationId: "med-1",
            medicationName: "Vitamin D",
            doseText: "1000 IE",
            scheduledAt: slot
        )
    }

    private func entry(
        _ medicationId: String = "med-1",
        slotOffset: TimeInterval = 0,
        recordedOffset: TimeInterval = 60,
        outcome: MedicationIntakeOutcome? = .taken
    ) -> ResolvedDose {
        ResolvedDose(
            medicationId: medicationId,
            slotAt: slot.addingTimeInterval(slotOffset),
            recordedAt: slot.addingTimeInterval(recordedOffset),
            outcome: outcome
        )
    }

    /// The presentation all four families (small, medium, rectangular,
    /// circular) read from the entry.
    private func presentation(
        ledger: [ResolvedDose],
        tap: WidgetDoseOutcomeStore.Kind? = nil,
        isStale: Bool = false,
        hasDose: Bool = true
    ) -> NextDosePresentation {
        let shown = hasDose && !isStale ? dose : nil
        return NextDosePresentation.decide(
            isStale: isStale,
            hasDose: shown != nil,
            outcome: NextDosePresentation.outcome(
                dose: shown,
                snapshotGeneratedAt: generatedAt,
                ledger: ledger,
                tap: tap
            )
        )
    }

    @Test("An open dose without ledger entry stays open")
    func open() {
        #expect(presentation(ledger: []) == .open(notSaved: false))
        #expect(presentation(ledger: [], tap: .notSaved) == .open(notSaved: true))
        #expect(!presentation(ledger: []).isSettled)
    }

    @Test("A slot in the ledger settles the dose for every family")
    func settledByLedger() {
        #expect(presentation(ledger: [entry()]) == .settled(queued: false))
        #expect(presentation(ledger: [entry(outcome: .skipped)]) == .settled(queued: false))
        #expect(presentation(ledger: [entry(slotOffset: 240)]).isSettled)
        // The ledger outranks a tap that saved nothing.
        #expect(presentation(ledger: [entry()], tap: .notSaved) == .settled(queued: false))
    }

    @Test("Entries for another medication, another slot or older than the snapshot do not settle")
    func unrelatedEntries() {
        #expect(presentation(ledger: [entry("med-2")]) == .open(notSaved: false))
        #expect(presentation(ledger: [entry(slotOffset: 3600)]) == .open(notSaved: false))
        #expect(presentation(ledger: [entry(recordedOffset: -7200)]) == .open(notSaved: false))
    }

    @Test("A tap settles the dose, queued reads as queued")
    func settledByTap() {
        #expect(presentation(ledger: [], tap: .recorded) == .settled(queued: false))
        #expect(presentation(ledger: [], tap: .queued) == .settled(queued: true))
    }

    @Test("Stale and empty outrank everything")
    func staleAndEmpty() {
        #expect(presentation(ledger: [entry()], isStale: true) == .stale)
        #expect(presentation(ledger: [entry()], hasDose: false) == .empty)
        #expect(NextDosePresentation.decide(isStale: true, hasDose: true, outcome: .recorded) == .stale)
    }

    @Test("The ledger's word on a slot: latest entry speaks, taken or skipped")
    func resolvedTaken() {
        #expect([ResolvedDose]().resolvedTaken(medicationId: "med-1", slotAt: slot) == nil)
        #expect([entry()].resolvedTaken(medicationId: "med-1", slotAt: slot) == true)
        #expect([entry(outcome: .skipped)].resolvedTaken(medicationId: "med-1", slotAt: slot) == false)
        #expect([entry(outcome: nil)].resolvedTaken(medicationId: "med-1", slotAt: slot) == true)
        let both = [entry(recordedOffset: 60, outcome: .skipped), entry(slotOffset: 30, recordedOffset: 120)]
        #expect(both.resolvedTaken(medicationId: "med-1", slotAt: slot) == true)
        #expect([entry()].resolvedTaken(medicationId: "med-1", slotAt: slot.addingTimeInterval(301)) == nil)
        #expect([entry()].resolvedTaken(
            medicationId: "med-1",
            slotAt: slot,
            recordedAfter: slot.addingTimeInterval(61)
        ) == nil)
    }
}
