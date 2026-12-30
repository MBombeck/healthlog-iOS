import Foundation
@testable import HealthLog
import Testing

/// **#365 (F4) — wrist and phone sheet store the identical number for the
/// identical entry, in every unit the app offers.**
@Suite("Watch entry units match the app (#365)")
struct WatchEntryUnitsMatchAppTests {
    @Test("pounds convert with the app's own factor", arguments: [44.0, 154.3, 180, 660])
    func pounds(dialled: Double) {
        let app = UnitPreferences(weight: .lb)
        let kg = WatchWeightUnit.lb.canonicalKg(fromDisplayed: dialled)
        #expect(kg == app.canonicalValue(fromDisplayed: dialled, kind: .weight))
        #expect(WatchWeightUnit.lb.displayed(fromKg: kg) == app.convertWeight(kg))
    }

    @Test("kPa convert with the app's own factor", arguments: [5.4, 10.7, 16, 34.6])
    func kPa(dialled: Double) {
        let app = UnitPreferences(bloodPressure: .kPa)
        let mmHg = WatchBloodPressureUnit.kPa.canonicalMmHg(fromDisplayed: dialled)
        #expect(mmHg == app.canonicalValue(fromDisplayed: dialled, kind: .bloodPressure))
        #expect(WatchBloodPressureUnit.kPa.displayed(fromMmHg: mmHg) == app.convertBloodPressure(mmHg))
    }

    @Test("the crown stays inside what the phone accepts, in either unit")
    func crownInsidePhoneRanges() throws {
        let weight = try #require(MeasurementRanges.range(for: .weight))
        for unit in [WatchWeightUnit.kg, .lb] {
            #expect(weight.contains(unit.canonicalKg(fromDisplayed: unit.entryRange.lowerBound)))
            #expect(weight.contains(unit.canonicalKg(fromDisplayed: unit.entryRange.upperBound)))
            #expect(unit.entryRange.contains(unit.entryDefault))
        }
        for unit in [WatchBloodPressureUnit.mmHg, .kPa] {
            for bound in [unit.systolicRange.lowerBound, unit.systolicRange.upperBound] {
                #expect(MeasurementRanges.bloodPressureSystolic.contains(unit.canonicalMmHg(fromDisplayed: bound)))
            }
            for bound in [unit.diastolicRange.lowerBound, unit.diastolicRange.upperBound] {
                #expect(MeasurementRanges.bloodPressureDiastolic.contains(unit.canonicalMmHg(fromDisplayed: bound)))
            }
        }
    }

    @Test("every app unit has its wire token, and the snapshot carries it")
    func wireTokens() {
        for unit in WeightUnit.allCases {
            #expect(WatchWeightUnit(unit).rawValue == unit.rawValue)
            #expect(WatchWeightUnit(unit).suffix == unit.unitSuffix)
        }
        for unit in BloodPressureUnit.allCases {
            #expect(WatchBloodPressureUnit(unit).rawValue == unit.rawValue)
            #expect(WatchBloodPressureUnit(unit).suffix == unit.unitSuffix)
        }
        let snapshot = WatchSnapshot.make(
            medications: [], derivedIntakes: [], recentMoods: [], signedIn: true,
            units: UnitPreferences(weight: .lb, bloodPressure: .kPa)
        )
        #expect(snapshot.entryUnits == WatchEntryUnits(weight: .lb, bloodPressure: .kPa, glucose: .mgdL))
    }
}
