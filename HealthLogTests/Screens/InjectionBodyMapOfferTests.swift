import Foundation
@testable import HealthLog
import Testing

/// HealthLog#1784: the body map on the take-a-dose sheet drew a fixed set of
/// dots (both arms, four abdomen quadrants, never the thighs) whatever the
/// medication allowed and whatever the person had excluded globally. The map
/// now draws exactly the effective allowed set, and the thighs have a dot.
@Suite("#1784 — the body map offers exactly the sites the medication allows")
struct InjectionBodyMapOfferTests {
    private static func decode(_ json: String) throws -> Medication {
        try JSONDecoder.hlDefault.decode(MedicationWireDTO.self, from: Data(json.utf8)).toDomain()
    }

    @Test("the reporter's settings: lower abdomen and thighs on, the rest excluded")
    func reporterSettings() {
        let effective = InjectionSiteEffectiveSet.effective(
            allowed: [],
            globalExcluded: [.abdomenLeftUpper, .abdomenRightUpper, .armLeft, .armRight]
        )
        #expect(InjectionBodyMap.markedSites(available: effective) == [
            .abdomenLeftLower, .abdomenRightLower, .thighLeft, .thighRight
        ])
    }

    @Test("a medication restricted on the web shows only its sites")
    func webRestrictedMedication() throws {
        // What the web wizard sends and the server echoes on GET /api/medications.
        let medication = try Self.decode("""
        {
            "id": "m1", "name": "Trulicity", "dose": "5 mg",
            "treatmentClass": "GLP1", "deliveryForm": "INJECTION",
            "trackInjectionSites": true,
            "allowedInjectionSites": ["THIGH_LEFT", "THIGH_RIGHT", "ABDOMEN_LEFT"]
        }
        """)
        let effective = InjectionSiteEffectiveSet.effective(
            allowed: medication.allowedInjectionSites,
            globalExcluded: []
        )
        #expect(InjectionBodyMap.markedSites(available: effective) == [
            .abdomenLeftLower, .thighLeft, .thighRight
        ])
    }

    @Test("a restriction set in the app survives the wire and shows only its sites")
    func appRestrictedMedication() {
        let chosen: Set<InjectionSite> = [.abdomenLeftUpper, .armRight]
        // Same body the Add and Edit sheets build.
        let wire = chosen.compactMap(\.serverRawValue).sorted()
        let parsed = wire.compactMap(InjectionSite.parseAllowedEntry)
        let effective = InjectionSiteEffectiveSet.effective(allowed: parsed, globalExcluded: [])
        #expect(InjectionBodyMap.markedSites(available: effective) == [.abdomenLeftUpper, .armRight])
    }

    @Test("a global exclusion wins over the medication's allow-list")
    func exclusionWins() {
        let effective = InjectionSiteEffectiveSet.effective(
            allowed: [.thighLeft, .armLeft],
            globalExcluded: [.armLeft]
        )
        #expect(InjectionBodyMap.markedSites(available: effective) == [.thighLeft])
    }

    @Test("no restriction and no exclusion: every site has a dot, thighs included")
    func everySiteHasADot() {
        for site in InjectionSite.serverCases {
            #expect(InjectionBodyMap.positions[site] != nil, "\(site) needs a dot")
        }
        let effective = InjectionSiteEffectiveSet.effective(allowed: [], globalExcluded: [])
        #expect(InjectionBodyMap.markedSites(available: effective) == InjectionSite.serverCases)
    }

    @Test("a site this build cannot name restricts to nothing, so no dot is drawn")
    func unknownSiteDrawsNothing() {
        let effective = InjectionSiteEffectiveSet.effective(allowed: [.unknown], globalExcluded: [])
        #expect(InjectionBodyMap.markedSites(available: effective).isEmpty)
    }

    @Test("the thigh dots sit on the upper thigh, below the abdomen")
    func thighDotsBelowAbdomen() throws {
        let thigh = try #require(InjectionBodyMap.positions[.thighLeft])
        let lowerAbdomen = try #require(InjectionBodyMap.positions[.abdomenLeftLower])
        #expect(thigh.y > lowerAbdomen.y)
        #expect(thigh.y < 0.65)
        #expect(thigh.x < 0.5)
        #expect(try #require(InjectionBodyMap.positions[.thighRight]).x > 0.5)
    }

    // MARK: - #212: the server's resolved offeredInjectionSites

    @Test("the server's offer is the only source when present, local exclusions do not touch it")
    func serverOfferWins() throws {
        let medication = try Self.decode("""
        {
            "id": "m1", "name": "Insulin", "dose": "10 IE",
            "deliveryForm": "INJECTION", "trackInjectionSites": true,
            "allowedInjectionSites": [],
            "offeredInjectionSites": ["ABDOMEN_LEFT", "THIGH_LEFT"]
        }
        """)
        // A stale local deny-list would remove the thigh; the server's word stands.
        let offered = medication.offeredInjectionSites(globalExcluded: [.thighLeft, .armLeft])
        #expect(offered == [.abdomenLeftLower, .thighLeft])
        #expect(medication.injectionSiteCaptureEnabled)
        #expect(InjectionBodyMap.markedSites(available: offered) == [.abdomenLeftLower, .thighLeft])
    }

    @Test("an empty server offer means nothing is offered, not every site")
    func emptyServerOfferOffersNothing() throws {
        // Empty allowedInjectionSites would mean "all eight"; an empty offer is the opposite.
        let injection = try Self.decode("""
        {
            "id": "m2", "name": "B12", "dose": "1 ml",
            "deliveryForm": "INJECTION", "trackInjectionSites": true,
            "allowedInjectionSites": [], "offeredInjectionSites": []
        }
        """)
        #expect(injection.offeredInjectionSites(globalExcluded: []).isEmpty)
        #expect(!injection.injectionSiteCaptureEnabled)

        // A GLP-1 used to be capture-eligible by class; the server's empty offer now decides.
        let glp1 = try Self.decode("""
        { "id": "m3", "name": "Trulicity", "dose": "5 mg", "treatmentClass": "GLP1",
          "offeredInjectionSites": [] }
        """)
        #expect(!glp1.injectionSiteCaptureEnabled)
        #expect(InjectionBodyMap.markedSites(available: glp1.offeredInjectionSites(globalExcluded: [])).isEmpty)
    }

    @Test("an older server without the field keeps the local derivation")
    func missingServerOfferDerivesLocally() throws {
        let medication = try Self.decode("""
        {
            "id": "m4", "name": "Insulin", "dose": "10 IE",
            "deliveryForm": "INJECTION", "trackInjectionSites": true,
            "allowedInjectionSites": ["THIGH_LEFT", "THIGH_RIGHT", "UPPER_ARM_LEFT"]
        }
        """)
        #expect(medication.offeredInjectionSites == nil)
        #expect(medication.injectionSiteCaptureEnabled)
        #expect(medication.offeredInjectionSites(globalExcluded: [.armLeft]) == [.thighLeft, .thighRight])
    }

    @Test("a site this build cannot name is not offered; the cache keeps the offer")
    func unknownOfferedSiteAndCacheRoundTrip() throws {
        let medication = try Self.decode("""
        {
            "id": "m5", "name": "Insulin", "dose": "10 IE",
            "deliveryForm": "INJECTION", "trackInjectionSites": true,
            "offeredInjectionSites": ["GLUTEAL_LEFT", "UPPER_ARM_RIGHT"]
        }
        """)
        #expect(medication.offeredInjectionSites == [.armRight])
        let cached = try JSONDecoder.hlDefault.decode(
            Medication.self,
            from: JSONEncoder.hlDefault.encode(medication)
        )
        #expect(cached.offeredInjectionSites == [.armRight])
    }
}
