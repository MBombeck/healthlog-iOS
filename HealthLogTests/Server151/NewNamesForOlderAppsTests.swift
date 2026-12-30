import Foundation
@testable import HealthLog
import Testing

/// New names of server 1.51 (contract `alte-apps-neue-namen.md`, server PR
/// #2277): every read says which of them this build can show, a name
/// it cannot show reads as the server's label or not at all, and shares below
/// a whole are accounted for.
@Suite("Server 1.51: new names, declared once and never shown raw", .serialized, .mockURLSession)
struct NewNamesForOlderAppsTests {
    private static let keys = ServerFeatureKeys.joined(["insights.readiness-night-parts", "nutrients.meal-codes"])

    // MARK: - The declaration

    @Test("a read names exactly the parts the app can show, and nothing on a server without the keys")
    func line() throws {
        #expect(DeclaredNewNames.readValue(featureKeys: nil) == nil)
        #expect(DeclaredNewNames.readValue(featureKeys: "daily.asks") == nil)
        let line = try #require(DeclaredNewNames.readValue(featureKeys: Self.keys))
        let named = line.split(separator: ",").map(String.init)
        #expect(named.suffix(2) == ["insights.readiness-night-parts", "nutrients.meal-codes"])
        // The app shows neither the rating of a night nor the week's offer here.
        #expect(!named.contains("sleep_rating") && !named.contains("bp_week_offer"))
        // Android's screen time has no name in the app; its key stays unsaid.
        #expect(!ServerFeatureKey.allCases.map(\.rawValue).contains("health-connect.screen-time"))
        #expect(!line.contains("screen-time"))
        // One key of the two is named alone.
        let one = try #require(DeclaredNewNames.readValue(featureKeys: "nutrients.meal-codes"))
        #expect(!one.contains("readiness") && one.hasSuffix(",nutrients.meal-codes"))
        // The digest says the same line.
        #expect(DailyDigestRepository.digestHeaders(featureKeys: Self.keys)[HeroItemKind.declaredHeader] == line)
    }

    @Test("every GET carries the line, whatever its route; a write never gets it from here")
    func everyRead() throws {
        let url = try #require(URL(string: "https://test.healthlog.local/api/a-route-of-tomorrow"))
        for method in [HTTPMethod.get, .post, .put, .patch, .delete] {
            var request = URLRequest(url: url)
            DeclaredNewNames.declare(on: &request, method: method, featureKeys: Self.keys)
            let sent = request.value(forHTTPHeaderField: HeroItemKind.declaredHeader)
            #expect((sent != nil) == (method == .get), "\(method.rawValue)")
        }
    }

    /// The guard: the client puts the line on the request it builds, and no
    /// repository words one of its own. A read that carried its own line would
    /// miss the next name.
    @Test("the line is written in one place and the client sets it on every request it builds")
    func onePlace() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = root.appendingPathComponent("HealthLog")
        let client = try String(contentsOf: app.appendingPathComponent("Services/APIClient.swift"), encoding: .utf8)
        #expect(client.contains("DeclaredNewNames.declare(on: &req, method: request.method)"))
        var writers: [String] = []
        for case let file as URL in FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) ?? .init()
            where file.pathExtension == "swift"
        {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains("HeroItemKind.declaredHeader") { writers.append(file.lastPathComponent) }
        }
        // The save of the layout names its switches, the digest repeats the line.
        #expect(writers.sorted() == ["DailyDigestRepository.swift", "DashboardRepository.swift", "DeclaredNewNames.swift"])
    }

    @Test("a stored answer from before the declaration is not read again")
    func cacheRows() {
        let before = DerivedMetricsRepository.batchKey(tokens: ["READINESS"], day: "2026-12-24", featureKeys: nil)
        let after = DerivedMetricsRepository.batchKey(tokens: ["READINESS"], day: "2026-12-24", featureKeys: Self.keys)
        #expect(before == .derivedBatch(token: "READINESS", day: "2026-12-24"))
        #expect(before != after)
        let single = DerivedMetricsRepository.singleKey(token: "READINESS", day: "2026-12-24", featureKeys: nil)
        #expect(single == .derivedMetric(metric: "READINESS", day: "2026-12-24"))
        #expect(single != DerivedMetricsRepository.singleKey(token: "READINESS", day: "2026-12-24", featureKeys: Self.keys))
        // A key the app does not declare changes no row.
        #expect(DeclaredNewNames.cacheMark(.dailyAsks, featureKeys: "daily.asks").isEmpty)
    }

    // MARK: - The readiness

    private struct Batch: Decodable {
        let metrics: [String: DerivedMetricDTO]
    }

    private static func batch(_ app: String) throws -> [String: DerivedMetricDTO] {
        try Contract151.answer("newnames/insights-derived-batch.get-READINESS-RECOVERY_SCORE.\(app)-app", as: Batch.self).metrics
    }

    @Test(
        "with the declaration readiness and recovery list every scored part by the app's name",
        arguments: ["READINESS", "RECOVERY_SCORE"]
    )
    func newParts(_ metric: String) throws {
        let dto = try #require(try Self.batch("neue")[metric])
        let rows = ScoreDetailModel.derived(dto, assessment: nil).rows
        #expect(rows.map(\.id) == ["hrv", "rhr", "sleep", "mood", "sleepDebt", "spo2"])
        #expect(rows.first { $0.id == "sleepDebt" }?.label == String(localized: "Sleep debt"))
        // No share, only points off: said in words, never "0 %".
        #expect(rows.last?.detail == String(localized: "insights.score.onlyLowers"))
        #expect(WellnessScorePresentation.unnamedShare(dto) == nil)
    }

    @Test("without it the shares stay true and one last row holds the rest")
    func rest() throws {
        let dto = try #require(try Self.batch("aeltere")["READINESS"])
        let rows = ScoreDetailModel.derived(dto, assessment: nil).rows
        #expect(rows.map(\.id) == ["hrv", "rhr", "sleep", "mood", "rest"])
        #expect(rows.last?.label == String(localized: "insights.score.rest"))
        #expect(rows.last?.detail == String(localized: "Weight · \(HLNumberFormat.percent(9))"))
        #expect(rows.last?.valueText == nil && rows.last?.target == nil)
    }

    private static func detail(_ name: String) throws -> ScoreDetail {
        try #require(try Contract151.answer("newnames/insights-derived.get-\(name)-app", as: ScoreDetailEnvelope.self).detail)
    }

    @Test("the method adds up: every input with the declaration, 85 and 15 percent without")
    func method() throws {
        let new = try ScoreTimelineModel.method(Self.detail("READINESS.neue").method, metric: "READINESS", isLoad: false).inputs
        #expect(new.map(\.id) == ["rhr", "hrv", "sleep", "mood", "respiratory", "load", "sleepDebt", "temperature", "spo2"])
        #expect(new.allSatisfy { !$0.title.isEmpty && $0.title != $0.id })
        let old = try ScoreTimelineModel.method(Self.detail("READINESS.aeltere").method, metric: "READINESS", isLoad: false).inputs
        #expect(old.map(\.id) == ["rhr", "hrv", "sleep", "mood", "respiratory", "rest"])
        #expect(old.last?.value == ScoreTimelineModel.shareText(0.15))
        // The strain's inputs carry no share, so nothing is missing from it.
        let strain = try ScoreTimelineModel.method(Self.detail("STRAIN_SCORE.neue").method, metric: "STRAIN_SCORE", isLoad: true).inputs
        #expect(strain.map(\.id) == ["workouts", "effort", "resting_hr"])
        #expect(strain[1].title == String(localized: "measurements.shortTypePhysicalEffort"))
    }

    @Test("a part of tomorrow reads as the server's label, without one it has no row")
    func partOfTomorrow() throws {
        let labelled = ScoreDetail.Component(key: "skinLoad", value: 70, label: "Hautbelastung")
        #expect(ScoreTimelineModel.factor(metric: "READINESS", part: labelled, criteria: [])?.label == "Hautbelastung")
        let bare = ScoreDetail.Component(key: "skinLoad", value: 70, label: "  ")
        #expect(ScoreTimelineModel.factor(metric: "READINESS", part: bare, criteria: []) == nil)

        let json = #"""
        [{"key":"hrv","value":80,"weight":0.6},{"key":"skinLoad","value":70,"weight":0.3,"label":"Skin load"},
         {"key":"x9","value":1,"weight":0.1},{"key":"temperature","value":90,"weight":null}]
        """#
        let parts = try JSONDecoder.hlDefault.decode([DerivedMetricDTO.Contributor].self, from: Data(json.utf8))
        let dto = DerivedMetricDTO(
            metric: "READINESS",
            status: "ok",
            value: .init(score: 80, components: parts),
            coverage: .init(requiredInputs: 7, presentInputs: 4, historyDays: 30, missing: []),
            confidence: nil,
            provenance: .init(inputs: [], source: "DAY", windowDays: 30, computedAt: Date()),
            reason: nil
        )
        let rows = ScoreDetailModel.derived(dto, assessment: nil).rows
        #expect(rows.map(\.id) == ["hrv", "skinLoad", "temperature", "rest"])
        #expect(rows[1].label == "Skin load")
        #expect(rows.last?.detail == String(localized: "Weight · \(HLNumberFormat.percent(10))"))
        // The tension line has keys alone: an unnamed one goes, an empty side takes the line.
        #expect(InsightsHealthScoreContent.tensionLine(.init(positive: ["hrv"], negative: ["x9"])) == nil)
        let line = try #require(InsightsHealthScoreContent.tensionLine(.init(positive: ["hrv"], negative: ["sleepDebt", "x9"])))
        #expect(!line.contains("x9") && line.contains(String(localized: "Sleep debt")))
    }

    // MARK: - Nutrients and the other lists

    @Test("the five nutrients of a meal have their names, an unknown one the server's, a bare code its words")
    func nutrients() throws {
        let new: NutrientOverviewDTO = try Contract151.answer("newnames/nutrients.get.neue-app")
        #expect(new.nutrients.map(\.rawNutrient) == [
            "magnesium",
            "chloride",
            "folic_acid",
            "trans_fat",
            "unsaturated_fat",
            "energy_from_fat"
        ])
        #expect(new.nutrients.allSatisfy { $0.nutrient != .unknown })
        let json = #"{"windowDays":14,"nutrients":[{"nutrient":"omega_9","unit":"mg","label":"Omega-9"},{"nutrient":"omega_7","unit":"mg","label":null}]}"#
        let page = try JSONDecoder.hlDefault.decode(NutrientOverviewDTO.self, from: Data(json.utf8))
        #expect(page.nutrients.map(\.displayName) == ["Omega-9", "Omega 7"])
        // The server's label can be the bare code; that is no name.
        let bare = NutrientOverviewRowDTO(
            nutrient: .unknown, unit: "mg", latestDay: "", latestAmount: 1, daysWithData: 1, rawNutrient: "omega_5", label: "omega_5"
        )
        #expect(bare.displayName == "Omega 5")
        #expect(MedicationIngredient(nutrient: "omega_5", amountPerUnit: 1, unit: "mg", label: "omega_5").displayName == "Omega 5")
        // The label survives the way through a cache.
        let again = try JSONDecoder.hlDefault.decode(NutrientOverviewDTO.self, from: JSONEncoder().encode(page))
        #expect(again == page)
    }

    @Test("the list of readings an app gets without the screen time key holds no type it cannot name")
    func readings() throws {
        let page: MeasurementListWireResponse = try Contract151.answer("newnames/measurements.get.aeltere-app")
        #expect(!page.measurements.isEmpty)
        #expect(page.measurements.compactMap { $0.toDomain() }.allSatisfy { !$0.kind.isUnknown })
    }

    @Test("no worked-out list shows the raw word for a name it does not know")
    func neverRaw() {
        let raw = "SOME_FUTURE_NAME"
        #expect(ServerName.measurement(raw) == nil)
        #expect(ServerName.measurement("RESTING_HEART_RATE") == MetricKind.restingHeartRate.displayName)
        #expect(IllnessVitalLabel.label(for: raw) == nil)
        #expect(InsightsRhythmEventsCard.eventLabel(for: raw) == nil)
        #expect(EnvironmentMovementSection.pollenName(raw) == nil)
        #expect(MoodBetterDayRowView.metricLabel(for: raw) == nil)
        #expect(MoodFactorCrosstabRowView.metricLabel(for: raw) == nil)
        #expect(MoodTagCatalogL10n.known("mood.tag.\(raw)") == nil)
        #expect(!TimelineWording.names(measurement: raw))
        #expect(CycleInsightFormatting.metricLabel(raw) == nil)
        #expect(CycleInsightFormatting.metricLabel("weight") != nil)
        #expect(!HKSyncDiagnosticsVocabulary.namesFreshnessType(raw))
        #expect(MetricTypeLocalisation.label(forType: raw) == MetricKind.unknown.displayName)
        #expect(ProfileRejectedField(path: raw, code: "x").fieldLabel == String(localized: "profile.rejected.field.other"))
    }

    @Test("what the person entered or picked stays, readable, whether or not anybody has named it")
    func ownEntriesStay() {
        let words = "Some future name", raw = "SOME_FUTURE_NAME"
        let tag = MoodTagDTO(key: "night_shift", labelKey: "mood.tag.night_shift", icon: nil)
        let factor = MoodTagDTO(key: "factor_noise", labelKey: "mood.tag.factor_noise", icon: nil, kind: .rated)
        // Offered as before, and read back from an entry with or without the catalog.
        #expect(MoodTagPicker.isVisibleBinary(tag) && MoodTagCatalog.isVisibleRated(factor))
        #expect(tag.localizedLabel == "Night shift" && factor.localizedLabel == "Factor noise")
        let catalog = MoodTagCatalog(categories: [.init(key: "own", labelKey: nil, icon: nil, tags: [tag, factor])])
        #expect(catalog.label(forTagKey: "night_shift") == "Night shift")
        #expect(MoodTagCatalogL10n.resolve("night_shift") == "Night shift")
        // An edit that touches nothing sends the same keys back.
        #expect(Set(catalog.orderedKeys(from: ["night_shift", "gone_tag"])) == ["night_shift", "gone_tag"])
        // The server's label wins as soon as it comes.
        #expect(MoodTagDTO(key: "night_shift", labelKey: "x.y", icon: nil, label: "Nachtdienst").localizedLabel == "Nachtdienst")

        #expect(IllnessDayLogRowContent.symptomLabel(IllnessSymptom(key: raw, severity: 2)) == "\(words) (2)")
        #expect(MedicationInventorySection.stateLabel(raw) == words)
        #expect(MedicationCard.categoryPillLabel(category: raw, label: nil) == "Some Future Name")
        #expect(MedicationCard.categoryPillLabel(category: raw, label: "Eigene") == "Eigene")
        #expect(TimelineWording(read: nil, units: .standard).title(forValue: raw) == words)
        #expect(MedicationIngredient(nutrient: "omega_9", amountPerUnit: 1, unit: "mg").displayName == "Omega 9")
        #expect(WorkoutFormatter.sportTitle(raw) == words)
        #expect(ServerName.readable("") == String(localized: "Unknown"))
    }
}
