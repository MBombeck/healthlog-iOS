import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// **A form never changes a number nobody touched.**
///
/// Each editor opens on a stored number, something else in it changes, and
/// what goes out is the stored number or no number at all. Before, a 0.125 mg
/// titration step came back as 0.12 for a new note, a rescue dose of 0.125 was
/// booked as 0.12, 0.0025 mg of B12 became 0.002 (some of them 0.003), and
/// 29.6667 tablets were 29.67 as soon as the sheet opened.
@Suite("Editors keep the stored number")
struct EntryKeepsStoredNumberTests {
    static let numbers = [0.125, 0.005, 0.0025, 0.375, 29.6667, 38.25, 159.6147, 1250, 12500.5]
    static let locales = ["de_DE", "en_US", "es_ES", "ru_RU"]

    @Test("the text a field opens with reads back as the stored number", arguments: numbers, locales)
    func entryTextRoundTrips(_ number: Double, _ locale: String) {
        let locale = Locale(identifier: locale)
        #expect(LocaleDecimalParser.parse(RecordedNumber.entryText(number, locale: locale), locale: locale) == number)
        #expect(RecordedNumber.entryText(nil, locale: locale).isEmpty)
    }

    // MARK: - HLNumberField

    @Test("a number field holds its value until its text changes", arguments: numbers, locales)
    func numberFieldHolds(_ number: Double, _ locale: String) {
        let locale = Locale(identifier: locale)
        let digits = 0 ... 2
        let opened = HLNumberEntry.text(for: number, fractionDigits: digits, locale: locale)
        #expect(HLNumberEntry.state(of: opened, holding: number, fractionDigits: digits, locale: locale) == .valid(number))
        #expect(HLNumberEntry.state(of: "7", holding: number, fractionDigits: digits, locale: locale) == .valid(7))
        #expect(HLNumberEntry.state(of: "", holding: number, fractionDigits: digits, locale: locale) == .empty)
    }

    @Test("a held value outside the range is still refused")
    func numberFieldRange() {
        #expect(HLNumberEntry.state(of: "500", holding: 500, range: 20 ... 300) == .outOfRange)
    }

    @Test("supply: only the expiry changed, no unit count goes out")
    func supplyCorrection() throws {
        let stored = 29.6667
        let shown = HLNumberEntry.text(for: stored, fractionDigits: 0 ... 2)
        let units = try #require(HLNumberEntry.state(of: shown, holding: stored, fractionDigits: 0 ... 2).value)
        let patch = MedicationSupplyEditorSheet.correctionPatch(
            units: units, initialUnits: stored, hasExpiry: true, expiry: .now, initialHasExpiry: false, initialExpiry: .now
        )
        #expect(patch?.unitsRemaining == nil)
    }

    // MARK: - Forms

    @Test("rescue dose: the plan's amount is booked as it is", arguments: numbers)
    func rescueDose(_ number: Double) {
        let draft = SeizureRescueDoseDraft(
            plan: SeizureTypeDTO(id: "t", label: nil, ilaeType: .unrecognized, rescueMedicationName: "M", rescueDoseAmount: number),
            givenAt: .now
        )
        #expect(draft.body.doseAmount == number)
    }

    @Test("nutrient target: only the direction changed", arguments: numbers)
    func nutrientTarget(_ number: Double) {
        let target = NutrientTargetEditorSheet.target(direction: .limit, valueText: RecordedNumber.entryText(number))
        #expect(target?.value == number)
    }

    @Test("composition: a second row changed, the first keeps its amount", arguments: numbers, locales)
    @MainActor
    func composition(_ number: Double, _ locale: String) {
        let model = MedicationCompositionEditorModel(
            medicationID: "m",
            lines: [
                MedicationIngredient(nutrient: "VITAMIN_B12", amountPerUnit: number, unit: "mg"),
                MedicationIngredient(nutrient: "ZINC", amountPerUnit: 10, unit: "mg")
            ],
            repository: nil,
            locale: Locale(identifier: locale)
        )
        #expect(!model.hasChanges)
        model.setAmount("12", for: model.rows[1].id)
        #expect(model.hasChanges)
        #expect(MedicationCompositionEditorModel.line(for: model.rows[0], locale: Locale(identifier: locale))?.amount == number)
    }

    @Test("day log: the note changed, the fever stays, in both units", arguments: [38.25, 37.94, 39.05])
    func fever(_ celsius: Double) {
        for units in [
            UnitPreferences(weight: .kg, glucose: .mgdL, system: .metric),
            UnitPreferences(weight: .lb, glucose: .mgdL, system: .imperial)
        ] {
            let opened = HLValueFormat.number(units.displayValue(celsius, kind: .bodyTemperature), fractionDigits: 0 ... 1)
            #expect(LogDaySheet.feverToSave(typed: opened, stored: (celsius, opened), units: units) == celsius)
        }
        let metric = UnitPreferences(weight: .kg, glucose: .mgdL, system: .metric)
        #expect(LogDaySheet.feverToSave(typed: "40", stored: (celsius, "38"), units: metric) == 40)
        #expect(LogDaySheet.feverToSave(typed: "", stored: nil, units: metric) == nil)
    }

    @Test("target band: the upper bound changed, the lower one stays")
    func targetBand() {
        let adapter = ThresholdMetric.weight.unitAdapter(UnitPreferences(weight: .lb, glucose: .mmolL, system: .imperial))
        let stored = ThresholdRange(min: 72.4567, max: 80)
        let seeded = InsightsTargetBandEditorSheet.Draft(min: "159.7", max: "176.4")
        let band = InsightsTargetBandEditorSheet.canonicalBand(
            .init(min: "159.7", max: "180"), seeded: seeded, stored: stored, adapter: adapter
        )
        #expect(band?.min == 72.4567)
        #expect(band?.max == adapter.toCanonical(180))
    }

    // MARK: - Titration step

    @Test("titration: the list shows every digit")
    @MainActor
    func titrationShowsDigits() {
        let step = { (value: Double, unit: String) in
            TitrationLadderEntry(server: .init(id: "s", effectiveFrom: .now, doseValue: value, doseUnit: unit))
        }
        for (value, unit) in [(0.125, "mg"), (125, "mcg"), (125, "µg")] {
            let text = TitrationLadderSection.formatDose(step(value, unit))
            #expect(text.contains("125") && text.hasSuffix("mg"), "\(text)")
        }
        let international = TitrationLadderSection.formatDose(step(10, "IE"))
        #expect(international.hasSuffix("IE"), "no unit is claimed that the server does not name")
    }

    /// Records the bodies of the edits.
    private final class PatchRecorder: APIClientProtocol, Sendable {
        let bodies = Mutex<[Data]>([])

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if let body = request.body { bodies.withLock { $0.append(body) } }
            throw HLError.unknown("recorded")
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("unused")
        }
    }

    @Test("titration: a new note sends no dose, a new dose sends its unit", arguments: [(0.125, "mg"), (250, "mcg"), (10, "IE")])
    @MainActor
    func titrationPatch(_ dose: Double, _ unit: String) async throws {
        let api = PatchRecorder()
        let store = try TitrationLadderStore(
            medicationID: "m",
            catalogDrug: nil,
            repo: GLP1LocalRepository(
                store: GLP1LocalStore(modelContainer: GLP1LocalStore.makeInMemory()),
                doseChangeServer: Glp1DoseChangeRepository(api: api)
            )
        )
        await store.load(serverChanges: [.init(id: "s", effectiveFrom: .now, doseValue: dose, doseUnit: unit)])
        await store.settleUpload()
        let entry = try #require(store.mergedTimeline.first)
        let reread = try #require(LocaleDecimalParser.parse(RecordedNumber.entryText(entry.dose)))
        await store.update(id: "s", effectiveFrom: entry.effectiveFrom, dose: reread, note: "new")
        await store.update(id: "s", effectiveFrom: entry.effectiveFrom, dose: reread + 1, note: "new")
        let sent = api.bodies.withLock { $0 }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect(sent.count == 2)
        #expect(sent.first?["doseValue"] == nil && sent.first?["doseUnit"] == nil)
        #expect(sent.first?["note"] as? String == "new")
        #expect(sent.last?["doseValue"] as? Double == reread + 1)
        #expect(sent.last?["doseUnit"] as? String == (unit == "IE" ? "IE" : "mg"))
    }
}
