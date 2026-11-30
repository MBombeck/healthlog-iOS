@testable import HealthLog
import Testing

/// **The wellbeing detail opens like the preventive-care detail** (Alex,
/// 29 Nov 2026): a tap on the card, the same sheet size, and no cross on a
/// sheet that slides up, closes by a swipe and holds nothing typed.
@MainActor
@Suite("Wellbeing detail sheet like preventive care")
struct WellbeingDetailSheetTests {
    @Test("both detail sheets open at the same size")
    func sameSize() {
        #expect(MentalHealthInstrumentDetail.size == VorsorgeReminderDetailSheet.size)
        #expect(MentalHealthInstrumentDetail.size == .standard)
    }

    @Test("neither detail sheet carries a cross; the swipe down always leaves")
    func noCross() {
        #expect(!MentalHealthInstrumentDetail.showsCloseButton)
        #expect(!VorsorgeReminderDetailSheet.showsCloseButton)
        // Nothing typed, nothing to lose: the swipe down is never held.
        #expect(HLSheetBar.closeStep(isDirty: false, isBusy: false) == .leaves)
    }
}
