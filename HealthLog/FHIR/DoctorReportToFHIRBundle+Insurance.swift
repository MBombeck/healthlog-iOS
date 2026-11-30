//
//  DoctorReportToFHIRBundle+Insurance.swift
//  HealthLog (iOS-only — imports ModelsR4 via SpeziFHIR)
//
//  The insurance number as a FHIR identifier by its country, byte-aligned
//  with the server's 1.50.0 exporter (`src/lib/fhir/resources/common.ts`,
//  `insuranceIdentifier`, and `coverage.ts`). Kept out of
//  `DoctorReportToFHIRBundle.swift`, whose length is frozen in the SwiftLint
//  baseline.
//

import Foundation
import ModelsR4

extension DoctorReportToFHIRBundle {
    /// The national identifier system per checked country: DE KVNR (fhir.de),
    /// AT SVNR (eHealth OID), CH AHVN13 (CH Core), NL BSN (Nictiz), FR INS-NIR.
    static let nationalInsuranceSystems: [String: String] = [
        "DE": "http://fhir.de/sid/gkv/kvid-10",
        "AT": "urn:oid:1.2.40.0.10.1.4.3.1",
        "CH": "urn:oid:2.16.756.5.32",
        "NL": "http://fhir.nl/fhir/NamingSystem/bsn",
        "FR": "urn:oid:1.2.250.1.213.1.4.8"
    ]

    static let identifierTypeSystem = "http://terminology.hl7.org/CodeSystem/v2-0203"
    static let coverageClassSystem = "http://terminology.hl7.org/CodeSystem/coverage-class"

    /// The stored number under its country's national system; any other
    /// country's member ID as type `MB` without a system, since it belongs to
    /// no national namespace. A number without a country is German.
    static func insuranceIdentifier(value: String, country: String?) -> Identifier {
        let identifier = Identifier()
        identifier.value = FHIRString(value).asPrimitive()
        if let system = nationalInsuranceSystems[InsuranceNumberCountry.resolve(country)] {
            identifier.system = FHIRPrimitiveFactory.uri(system).asPrimitive()
        } else {
            let coding = Coding()
            coding.system = FHIRPrimitiveFactory.uri(identifierTypeSystem).asPrimitive()
            coding.code = FHIRString("MB").asPrimitive()
            coding.display = FHIRString("Member Number").asPrimitive()
            let type = CodeableConcept()
            type.coding = [coding]
            identifier.type = type
        }
        return identifier
    }

    /// A US plan's group number as `Coverage.class` (`group`), else `nil`.
    static func groupNumberClass(for cover: DoctorReportSpec.Cover) -> [CoverageClass]? {
        guard let group = cover.insuranceGroupNumberLine else { return nil }
        let coding = Coding()
        coding.system = FHIRPrimitiveFactory.uri(coverageClassSystem).asPrimitive()
        coding.code = FHIRString("group").asPrimitive()
        let type = CodeableConcept()
        type.coding = [coding]
        return [CoverageClass(type: type, value: FHIRString(group).asPrimitive())]
    }
}
