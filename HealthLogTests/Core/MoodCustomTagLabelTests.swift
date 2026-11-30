import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// M13 (bughunt 6): a custom mood tag's name rides in `label`; its `labelKey`
/// is only `custom:<id>`. Without `label` every custom tag read the same
/// neutral fallback in "Better days" and "Influence".
@Suite("Mood: custom tag names (M13)")
struct MoodCustomTagLabelTests {
    @Test("both rows decode the custom tag's own name")
    func customLabelDecodes() throws {
        let influence = try JSONDecoder.hlDefault.decode(TagInfluenceRow.self, from: Data(#"""
        {"tag":"ct_1","labelKey":"custom:ct_1","label":"Yoga","categoryKey":"custom","icon":null,
         "withDays":9,"withoutDays":20,"withAvg":4.1,"withoutAvg":3.5,"delta":0.6,"pValue":0.03,"confidence":"medium"}
        """#.utf8))
        #expect(MoodCustomTagLabel.resolve(influence.label) == "Yoga")

        let factor = try JSONDecoder.hlDefault.decode(BetterDayFactor.self, from: Data(#"""
        {"source":"tag","key":"ct_2","labelKey":"custom:ct_2","label":" Sauna ","direction":"up",
         "n":8,"confidence":"low","delta":0.4}
        """#.utf8))
        #expect(MoodCustomTagLabel.resolve(factor.label) == "Sauna")
    }

    @Test("a catalogue tag has no label and keeps its catalogue name")
    func catalogueTagHasNoLabel() throws {
        let factor = try JSONDecoder.hlDefault.decode(BetterDayFactor.self, from: Data(#"""
        {"source":"tag","key":"happy","labelKey":"mood.tag.happy","label":null,"direction":"up",
         "n":8,"confidence":"low","delta":0.4}
        """#.utf8))
        #expect(MoodCustomTagLabel.resolve(factor.label) == nil)
        #expect(factor.labelKey == "mood.tag.happy")
    }
}
