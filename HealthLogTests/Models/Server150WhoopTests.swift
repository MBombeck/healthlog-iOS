import Foundation
@testable import HealthLog
import Testing

/// **#210 — server 1.50 reads four more WHOOP values.** Everything is
/// additive: a device's own sleep debt, the `SLEEP_DEBT` type, a workout's
/// strain and the measured maximum heart rate behind the zones.
@Suite("Server 1.50 — WHOOP sleep debt, SLEEP_DEBT, workout strain, zones HRmax")
struct Server150WhoopTests {
    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func debt(source: String?, debtMinutes: Int = 95, windowNights: Int = 5) throws -> SleepDebtDTO {
        let sourceField = source.map { #","source":"\#($0)""# } ?? ""
        let json = """
        {"state":"ready","debtMinutes":\(debtMinutes),"needMinutes":480,"nightsCounted":\(windowNights),\
        "windowNights":\(windowNights),"nightsUntilReady":0\(sourceField)}
        """
        return try decoder().decode(SleepDebtDTO.self, from: Data(json.utf8))
    }

    // MARK: - 1. Sleep debt from the device

    @Test("a WHOOP debt names the device under the figure, never a window of one night")
    func whoopDebtCaptionNamesTheDevice() throws {
        let debt = try Self.debt(source: "WHOOP", windowNights: 1)
        #expect(debt.deviceSource == "WHOOP")
        let caption = SleepDebtCard.caption(for: debt)
        #expect(caption == "WHOOP")
        #expect(caption != String(localized: "sleep.debt.caption \(1)"))
    }

    @Test("a settled WHOOP debt still names the device")
    func settledWhoopDebtNamesTheDevice() throws {
        let debt = try Self.debt(source: "WHOOP", debtMinutes: 0, windowNights: 1)
        #expect(debt.isCaughtUp)
        #expect(SleepDebtCard.caption(for: debt) == "WHOOP")
    }

    @Test("the computed balance, and an older server without a source, keep the window caption")
    func computedDebtKeepsTheWindow() throws {
        for source in ["COMPUTED", nil] as [String?] {
            let debt = try Self.debt(source: source)
            #expect(debt.deviceSource == nil)
            #expect(SleepDebtCard.caption(for: debt) == String(localized: "sleep.debt.caption \(5)"))
        }
        let clear = try Self.debt(source: "COMPUTED", debtMinutes: 0)
        #expect(SleepDebtCard.caption(for: clear) == String(localized: "sleep.debt.clearCaption \(5)"))
    }

    @Test("the sleep page's (i) explains the computed balance only when the page shows it")
    func infoSheetFollowsTheDebtSource() {
        let computedInfo = String(localized: "sleep.debt.computedInfo")
        let computed = InsightsMetricInfo.content(for: .sleep, showsCorrelation: false)
        #expect(computed.sections.contains { $0.paragraphs.contains(computedInfo) })
        let device = InsightsMetricInfo.content(for: .sleep, showsCorrelation: false, sleepDebtDevice: "WHOOP")
        #expect(!device.sections.contains { $0.paragraphs.contains(computedInfo) })
        #expect(device.sections.map(\.title).contains(String(localized: "sleep.chronotype.title")))
    }

    // MARK: - 2. SLEEP_DEBT

    @Test("SLEEP_DEBT decodes onto its own kind, in minutes, named with the glossary term")
    func sleepDebtTypeDecodes() throws {
        let json = Data("""
        {"measurements":[
          {"id":"a","type":"SLEEP_DEBT","value":42,"unit":"minutes","measuredAt":"2026-11-30T06:10:00Z","source":"WHOOP"},
          {"id":"b","type":"ACTIVITY_STEPS","value":900,"measuredAt":"2026-11-30T08:00:00Z"}
        ]}
        """.utf8)
        let page = try Self.decoder().decode(MeasurementListWireResponse.self, from: json)
        #expect(page.measurements.count == 2)
        let row = try #require(page.measurements.first { $0.id == "a" })
        #expect(row.type == .sleepDebt)
        let domain = try #require(row.toDomain())
        #expect(domain.kind == .sleepDebt)
        #expect(domain.value.primaryComponent == 42)
        #expect(MetricKind.sleepDebt.unit == "min")
        #expect(MetricKind.sleepDebt.descriptor.kind == .sleepDebt)
        #expect(MetricKind.sleepDebt.displayName == String(localized: "Sleep debt"))
        // The glossary has no short form for it: the name stands.
        #expect(MetricKind.sleepDebt.descriptor.shortTitle.key == MetricKind.sleepDebt.descriptor.title.key)
        #expect(CategoryAssignmentMap.bundledFallback.categoryId(forRawType: "SLEEP_DEBT") == "sleep")
    }

    private static func localized(_ key: String, _ language: String) -> String? {
        guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return nil }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    @Test("the glossary term, on the metric and on the debt card alike, in every shipped language")
    func glossaryTerm() {
        let terms = ["de": "Schlafschuld", "en": "Sleep debt", "nl": "Slaaptekort", "es": "Deuda de sueño", "ko": "수면 부채"]
        for (language, term) in terms {
            #expect(Self.localized("Sleep debt", language) == term, "\(language)")
            #expect(Self.localized("sleep.debt.title", language) == term, "\(language)")
        }
    }

    // MARK: - 4. Strain on a workout

    @Test("performance.strain decodes, and an older payload without it stays empty")
    func strainDecodes() throws {
        let strain = try Self.decoder().decode(
            WorkoutPerformanceDTO.self,
            from: Data(#"{"strain":12.34,"trainingLoad":148}"#.utf8)
        )
        #expect(strain.strain == 12.34)
        #expect(strain.hasFigures)
        let older = try Self.decoder().decode(WorkoutPerformanceDTO.self, from: Data(#"{"trainingLoad":148}"#.utf8))
        #expect(older.strain == nil)
    }

    @Test("the figures grid takes the server's strain, else the WHOOP metadata of an older server")
    func strainTileSource() {
        let performance = WorkoutPerformanceDTO(strain: 9.8)
        let metadata = WorkoutMetadataDTO(whoopWorkoutStrain: 12.3)
        #expect(WorkoutDetailView.strain(performance: performance, metadata: metadata) == 9.8)
        #expect(WorkoutDetailView.strain(performance: nil, metadata: metadata) == 12.3)
        #expect(WorkoutDetailView.strain(performance: WorkoutPerformanceDTO(), metadata: nil) == nil)
        // A rested 0 from the server is a figure; a 0 in old metadata is not.
        #expect(WorkoutDetailView.strain(performance: WorkoutPerformanceDTO(strain: 0), metadata: nil) == 0)
        #expect(WorkoutDetailView.strain(performance: nil, metadata: WorkoutMetadataDTO(whoopWorkoutStrain: 0)) == nil)
    }

    @Test("strain is a tile, not a second row in the performance card")
    func strainIsNotARow() {
        let rows = WorkoutDetailView.performanceRows(WorkoutPerformanceDTO(strain: 9.8, trainingLoad: 148))
        #expect(rows.map(\.id) == ["load"])
    }

    @Test("strain reads like the web's statsStrain, with one decimal")
    func strainWording() {
        let terms = ["de": "Belastung", "en": "Strain", "nl": "Belasting", "es": "Esfuerzo", "ko": "부하"]
        for (language, term) in terms {
            #expect(Self.localized("Strain", language) == term, "\(language)")
        }
        #expect(HLValueFormat.number(12.34, fractionDigits: 1 ... 1, locale: Locale(identifier: "de")) == "12,3")
    }

    // MARK: - 5. Measured HRmax in the zones

    @Test("the zones carry the server's HRmax and bounds as they come")
    func zonesTakeTheServersBounds() throws {
        let zones = try Self.decoder().decode(WorkoutZonesDTO.self, from: Data("""
        {"model":"tanaka","hrMax":196,"zones":[
          {"zone":1,"lowBpm":98,"highBpm":118,"seconds":120},
          {"zone":5,"lowBpm":176,"highBpm":null,"seconds":30}
        ]}
        """.utf8))
        #expect(zones.hrMax == 196)
        #expect(zones.zones.map(\.lowBpm) == [98, 176])
        #expect(zones.zones.first?.highBpm == 118)
    }
}
