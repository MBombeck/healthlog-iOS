import Foundation
@testable import HealthLog
import Testing

/// **M10 (Bughunt 3) — side effects in the server's own taxonomy and scale.**
///
/// `src/lib/medications/side-effects/taxonomy.ts`: 21 entries in five
/// categories, severity 1 to 5 with five web labels. The app used to send
/// "headache" as `DIZZINESS`, read twelve entries as unknown and offer three
/// steps mapped to 1, 3 and 5.
@MainActor
@Suite("M10 — side-effect taxonomy and severity")
struct SideEffectTaxonomyM10Tests {
    /// `SIDE_EFFECT_ENTRIES_BY_CATEGORY`, verbatim.
    static let serverEntries = [
        "NAUSEA", "VOMITING", "DIARRHEA", "CONSTIPATION", "ABDOMINAL_PAIN",
        "HYPOGLYCEMIA_SYMPTOMS", "DEHYDRATION", "ANOREXIA", "ELECTROLYTE_FATIGUE",
        "INJECTION_REDNESS", "INJECTION_SWELLING", "INJECTION_BRUISING", "INJECTION_INDURATION",
        "BRAIN_FOG", "DIZZINESS", "LOW_MOOD", "LOW_ENERGY",
        "EARLY_SATIETY", "GASTROPARESIS_LIKE", "DYSGEUSIA", "GALLBLADDER_DISCOMFORT"
    ]

    @Test("every server entry reads as its own kind and writes back unchanged")
    func everyEntryRoundTrips() {
        for entry in Self.serverEntries {
            let kind = SideEffectKind.from(serverEntry: entry)
            #expect(kind != .unknown, "\(entry) must not be unknown")
            #expect(kind.serverEntry == entry)
        }
        #expect(Set(Self.serverEntries.map(SideEffectKind.from(serverEntry:))).count == 21)
    }

    @Test("without the 1.50 key the picker offers the 21 entries in the web's order, and no headache")
    func pickerMatchesServer() {
        #expect(SideEffectKind.pickerCases(headacheOffered: false).compactMap(\.serverEntry) == Self.serverEntries)
        // Server 1.50.0 appended HEADACHE; a stored row of it reads as itself.
        #expect(SideEffectKind(storedRaw: "HEADACHE") == .headache)
    }

    @Test("a tablet is not asked about its injection site, only a GLP-1 medication about its own group (#302)")
    func groupsPerMedication() {
        let offered = SideEffectKind.Category.offered(for:)
        #expect(offered(Self.medication(form: "ORAL", drugClass: nil)) == [.gastrointestinal, .metabolic, .cognitive])
        #expect(offered(Self.medication(form: "INJECTION", drugClass: nil))
            == [.gastrointestinal, .metabolic, .injectionSite, .cognitive])
        #expect(offered(Self.medication(form: nil, drugClass: "GLP1")) == SideEffectKind.Category.allCases)
    }

    private static func medication(form: String?, drugClass: String?) -> Medication {
        Medication(id: "m", name: "M", dose: "1", treatmentClass: drugClass, schedule: MedicationSchedule(times: []), deliveryForm: form)
    }

    @Test("each entry has its own name")
    func namesAreDistinct() {
        let names = SideEffectKind.pickerCases(headacheOffered: true).map { SideEffectsLogbookSection.kindLabel($0) }
        #expect(Set(names).count == 22)
        // Server 1.51.0: known by name, in no built-in group.
        let general: [SideEffectKind] = [.skinReaction, .other]
        #expect(Set(names + general.map { SideEffectsLogbookSection.kindLabel($0) }).count == 24)
        #expect(SideEffectKind.pickerCases(headacheOffered: true).allSatisfy { !general.contains($0) })
        #expect(!names.contains(SideEffectsLogbookSection.kindLabel(.unknown)))
    }

    @Test("five severity steps with five labels, as on the web")
    func fiveSteps() {
        let labels = (1 ... 5).map { SideEffectsLogbookSection.severityLabel($0) }
        #expect(Set(labels).count == 5)
        #expect((1 ... 5).allSatisfy { SideEffectsLogbookSection.severityStatus($0) != nil })
        #expect(SideEffectSeverityBridge.labelKey(3) == "significant")
    }

    @Test("rows stored before the change read as what the server got")
    func legacyRowsUpdatePath() {
        // Stored "headache" went out as DIZZINESS; the device now says so.
        #expect(SideEffectKind(storedRaw: "headache") == .dizziness)
        #expect(SideEffectKind(storedRaw: "fatigue") == .lowEnergy)
        #expect(SideEffectKind(storedRaw: "appetite_loss") == .anorexia)
        #expect(SideEffectKind(storedRaw: "injection_site_reaction") == .injectionRedness)
        // Old 0 to 3 slider, converted the way it was sent.
        let legacy = SideEffectEntrySnapshot(
            id: "l", medicationID: "m", loggedAt: .now, kindRaw: "nausea", severity: 2, note: nil, createdAt: .now
        )
        #expect(legacy.likertSeverity == 3)
        // A new row stores the server scale as is.
        let current = SideEffectEntrySnapshot(
            id: "n", medicationID: "m", loggedAt: .now, kindRaw: "NAUSEA", severity: 4, note: nil, createdAt: .now
        )
        #expect(current.likertSeverity == 4)
        #expect(current.kind == .nausea)
    }
}
