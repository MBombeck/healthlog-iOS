import Foundation
@testable import HealthLog
import Testing

/// Server 1.50 (HealthLog#1790, #213): a marker without a unit takes one
/// later, a reading for such a marker is refused until it has one, and the
/// seed catalog gains the eye and hearing test.
@Suite("Lab markers: a unit named later, eye and hearing test seeds")
struct LabMarkerUnitLaterTests {
    private static func marker(id: String, name: String, unit: String, aliases: [String] = []) -> BiomarkerDTO {
        BiomarkerDTO(
            id: id, name: name, unit: unit, lowerBound: nil, upperBound: nil, panel: nil,
            hasContext: false, context: nil, createdAt: "", updatedAt: "", aliases: aliases
        )
    }

    // MARK: - The unit lock

    @Test("only a real unit shows the lock note; a marker without one and a new marker do not")
    func lockNoteOnlyOnRealUnit() {
        #expect(LabUnit.markerUnitLocks(stored: "mg/dL"))
        #expect(LabUnit.markerUnitLocks(stored: "dB HL"))
        #expect(!LabUnit.markerUnitLocks(stored: ""))
        #expect(!LabUnit.markerUnitLocks(stored: " "))
        #expect(!LabUnit.markerUnitLocks(stored: "1"))
        #expect(!LabUnit.markerUnitLocks(stored: nil), "a new marker has nothing to lock")
    }

    @Test("a marker without a unit stays editable on a 1.50 server")
    func noUnitEditableOn150() throws {
        let defaults = try #require(UserDefaults(suiteName: "labs.unitlater.\(UUID().uuidString)"))
        KnownServerVersion.record(ServerVersionInfo(version: "1.50.0"), defaults: defaults)
        #expect(LabUnit.markerUnitEditable(stored: "", defaults: defaults))
        #expect(LabUnit.markerUnitEditable(stored: "1", defaults: defaults))
        #expect(LabUnit.markerPatchUnit(stored: "1", edited: "dpt") == "dpt", "the new unit is sent")
    }

    // MARK: - Refusals

    @Test("422 biomarkers.unit.locked and labs.unit.unset get their own sentences")
    func refusalSentences() {
        let locked = HLError.server(status: 422, code: "biomarkers.unit.locked", message: "x")
        let unset = HLError.server(status: 422, code: "labs.unit.unset", message: "x")
        #expect(LabsRefusal.sentence(for: locked) == String(localized: "labs.refusal.unitLocked"))
        #expect(LabsRefusal.sentence(for: unset) == String(localized: "labs.refusal.unitUnset"))
        #expect(LabsRefusal.isMarkerUnitUnset(unset))
        #expect(!LabsRefusal.isMarkerUnitUnset(locked))
        #expect(!LabsRefusal.isMarkerUnitUnset(HLError.refusedWithReason(code: "labs.unit.mismatch", reason: "unknown_unit")))
    }

    @Test("the refusal points at the linked marker, else the one the analyte names")
    func markerNeedingUnit() {
        let markers = [
            Self.marker(id: "bm_va", name: "Visus, rechtes Auge", unit: "1"),
            Self.marker(id: "bm_prot", name: "Urine protein", unit: "", aliases: ["Eiweiß im Urin"])
        ]
        #expect(LabsRefusal.markerNeedingUnit(linkedId: "bm_va", analyte: "", in: markers)?.id == "bm_va")
        #expect(LabsRefusal.markerNeedingUnit(linkedId: nil, analyte: " urine PROTEIN ", in: markers)?.id == "bm_prot")
        #expect(LabsRefusal.markerNeedingUnit(linkedId: nil, analyte: "Harnstoff", in: markers) == nil)
        #expect(LabsRefusal.markerNeedingUnit(linkedId: nil, analyte: "Eiweiß im Urin", in: markers)?.id == "bm_prot")
        #expect(LabsRefusal.markerNeedingUnit(linkedId: nil, analyte: "", in: markers) == nil)
        #expect(LabsRefusal.markerNeedingUnit(linkedId: "gone", analyte: "Urine protein", in: markers) == nil)
    }

    // MARK: - History after a unit change

    @Test("the marker page refetches its history when the unit changes")
    func historyKeyFollowsTheUnit() {
        let before = Self.marker(id: "bm_1", name: "Visus", unit: "1")
        let after = Self.marker(id: "bm_1", name: "Visus", unit: "dpt")
        #expect(BiomarkerDetailScreen.historyKey(marker: before, analyte: "Visus")
            != BiomarkerDetailScreen.historyKey(marker: after, analyte: "Visus"))
        #expect(BiomarkerDetailScreen.historyKey(marker: nil, analyte: "Visus") == "Visus")
    }

    // MARK: - Seeds and categories

    @Test("the eye and hearing test bring 18 seeds in two new panels, right before left")
    func eyeAndHearingSeeds() throws {
        let vision = BiomarkerSeedCatalog.seeds(in: .vision)
        let hearing = BiomarkerSeedCatalog.seeds(in: .hearing)
        #expect(vision.map(\.slug) == [
            "visual-acuity-right", "visual-acuity-left", "sphere-right", "sphere-left", "cylinder-right", "cylinder-left"
        ])
        #expect(hearing.count == 12)
        #expect(hearing.first?.slug == "hearing-250-right")
        #expect(hearing.last?.slug == "hearing-8000-left")
        #expect(hearing.allSatisfy { $0.unit == "dB HL" && $0.lowerBound == nil && $0.upperBound == 20 })
        let acuity = try #require(BiomarkerSeedCatalog.seed(slug: "visual-acuity-left"))
        #expect(LabUnit.isUnity(acuity.unit), "visual acuity is a number without a unit")
        let sphere = try #require(BiomarkerSeedCatalog.seed(slug: "sphere-right"))
        #expect(sphere.unit == "dpt" && sphere.lowerBound == nil && sphere.upperBound == nil)
        #expect(!(vision + hearing).contains { $0.hasExplainer })
        #expect(Array(BiomarkerSeedPanel.allCases.suffix(2)) == [.vision, .hearing], "web panel order")
    }

    @Test("every new seed and panel has a name in the catalog, and the marker name has plain spaces")
    func seedNamesResolve() {
        for seed in BiomarkerSeedCatalog.seeds(in: .vision) + BiomarkerSeedCatalog.seeds(in: .hearing) {
            #expect(seed.displayName != seed.slug, "no catalog name for \(seed.slug)")
            #expect(!seed.markerName.contains("\u{00A0}"))
        }
        #expect(BiomarkerSeedPanel.vision.displayName != "vision")
        #expect(BiomarkerSeedPanel.hearing.displayName != "hearing")
        #expect(LabPanelName.display("vision") == BiomarkerSeedPanel.vision.displayName)
        #expect(LabPanelName.display("hearing") == BiomarkerSeedPanel.hearing.displayName)
    }
}
