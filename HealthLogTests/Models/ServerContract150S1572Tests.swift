import Foundation
@testable import HealthLog
import Testing

/// **Server 1.50.0, HealthLog#1572 (#201): three additive fields, each
/// behind its own feature key.**
///
/// - `HEADACHE` side-effect entry (`medication.side-effect-headache`).
/// - `lowStockTriggerDays` on the medication answers
///   (`medication.low-stock-trigger`).
/// - `glucose` as a briefing `sourceMetric` (`insights.briefing-glucose`).
///
/// Each part pins the gate, the decoding, the unchanged behaviour against a
/// 1.49 server and the tolerance for a value this build does not know.
@MainActor
@Suite("Server 1.50 #1572 — headache, low-stock trigger, briefing glucose")
struct ServerContract150S1572Tests {
    // MARK: - Feature keys

    private static func suite() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "s1572-\(UUID().uuidString)"))
    }

    @Test("the two keys open only when the server lists them")
    func keysGate() throws {
        let defaults = try Self.suite()
        #expect(!ServerFeatureKeys.isOpen(.sideEffectHeadache, defaults: defaults))
        #expect(!ServerFeatureKeys.isOpen(.lowStockTrigger, defaults: defaults))
        // A 1.49 answer: other keys, none of these.
        ServerFeatureKeys.record(["daily.morning", "insights.chart-context"], defaults: defaults)
        #expect(!ServerFeatureKeys.isOpen(.sideEffectHeadache, defaults: defaults))
        #expect(!ServerFeatureKeys.isOpen(.lowStockTrigger, defaults: defaults))
        ServerFeatureKeys.record(
            ["medication.side-effect-headache", "medication.low-stock-trigger", "insights.briefing-glucose"],
            defaults: defaults
        )
        #expect(ServerFeatureKeys.isOpen(.sideEffectHeadache, defaults: defaults))
        #expect(ServerFeatureKeys.isOpen(.lowStockTrigger, defaults: defaults))
        ServerFeatureKeys.forget(defaults: defaults)
        #expect(!ServerFeatureKeys.isOpen(.sideEffectHeadache, defaults: defaults))
    }

    // MARK: - 1. HEADACHE

    /// The 1.49 taxonomy (`SIDE_EFFECT_ENTRIES_BY_CATEGORY` before 0572).
    static let serverEntries149 = [
        "NAUSEA", "VOMITING", "DIARRHEA", "CONSTIPATION", "ABDOMINAL_PAIN",
        "HYPOGLYCEMIA_SYMPTOMS", "DEHYDRATION", "ANOREXIA", "ELECTROLYTE_FATIGUE",
        "INJECTION_REDNESS", "INJECTION_SWELLING", "INJECTION_BRUISING", "INJECTION_INDURATION",
        "BRAIN_FOG", "DIZZINESS", "LOW_MOOD", "LOW_ENERGY",
        "EARLY_SATIETY", "GASTROPARESIS_LIKE", "DYSGEUSIA", "GALLBLADDER_DISCOMFORT"
    ]

    @Test("with the key the picker offers headache in COGNITIVE after dizziness, as the server orders it")
    func headacheOfferedWithKey() {
        let stored = ServerFeatureKeys.joined(["medication.side-effect-headache"])
        let open = ServerFeatureKeys.isOpen(.sideEffectHeadache, in: stored)
        #expect(open)
        #expect(SideEffectKind.Category.cognitive.pickerKinds(headacheOffered: open).compactMap(\.serverEntry)
            == ["BRAIN_FOG", "DIZZINESS", "HEADACHE", "LOW_MOOD", "LOW_ENERGY"])
        #expect(SideEffectKind.pickerCases(headacheOffered: true).count == 22)
        #expect(SideEffectKind.headache.serverEntry == "HEADACHE")
        #expect(SideEffectsLogbookSection.kindLabel(.headache) != SideEffectsLogbookSection.kindLabel(.dizziness))
        #expect(SideEffectsLogbookSection.kindLabel(.headache) != SideEffectsLogbookSection.kindLabel(.unknown))
    }

    @Test("without the key (1.49) the picker is the 21 entries exactly as before")
    func headacheHiddenWithoutKey() {
        let open = ServerFeatureKeys.isOpen(.sideEffectHeadache, in: ServerFeatureKeys.joined(["daily.morning"]))
        #expect(!open)
        #expect(!SideEffectKind.pickerCases(headacheOffered: open).contains(.headache))
        #expect(SideEffectKind.pickerCases(headacheOffered: open).compactMap(\.serverEntry)
            == Self.serverEntries149)
    }

    private static func sideEffectList(_ entries: [String]) -> Data {
        let rows = entries.enumerated().map { index, entry in
            """
            {"id":"se-\(index)","userId":"u","medicationId":"m","category":"COGNITIVE","entry":"\(entry)",\
            "severity":3,"occurredAt":"2026-11-20T08:00:00.000Z","notes":null,\
            "createdAt":"2026-11-20T08:00:00.000Z","updatedAt":"2026-11-20T08:00:00.000Z"}
            """
        }
        return Data(#"{"items":[\#(rows.joined(separator: ","))],"meta":{"total":\#(entries.count)}}"#.utf8)
    }

    @Test("a HEADACHE row decodes and reads as headache, the list around it stays whole")
    func headacheRowDecodes() throws {
        let list = try JSONDecoder.hlDefault.decode(
            MedicationSideEffectListDTO.self,
            from: Self.sideEffectList(["DIZZINESS", "HEADACHE", "NAUSEA"])
        )
        #expect(list.items.count == 3)
        #expect(list.items.map { SideEffectKind.from(serverEntry: $0.entry) } == [.dizziness, .headache, .nausea])
    }

    @Test("an entry this build does not know keeps the row and the list, read as no particular symptom")
    func unknownEntryTolerated() throws {
        let list = try JSONDecoder.hlDefault.decode(
            MedicationSideEffectListDTO.self,
            from: Self.sideEffectList(["NAUSEA", "TINNITUS", "HEADACHE"])
        )
        #expect(list.items.count == 3)
        #expect(SideEffectKind.from(serverEntry: list.items[1].entry) == .unknown)
        #expect(SideEffectKind.unknown.serverEntry == nil)
    }

    @Test("update path: a row stored on the device as old 'headache' still reads as DIZZINESS, what the server holds")
    func legacyHeadacheStaysDizziness() {
        #expect(SideEffectKind(storedRaw: "headache") == .dizziness)
        #expect(SideEffectKind(storedRaw: "HEADACHE") == .headache)
        let legacy = SideEffectEntrySnapshot(
            id: "l", medicationID: "m", loggedAt: .now, kindRaw: "headache", severity: 2, note: nil, createdAt: .now
        )
        #expect(legacy.kind == .dizziness)
        let current = SideEffectEntrySnapshot(
            id: "n", medicationID: "m", loggedAt: .now, kindRaw: "HEADACHE", severity: 2, note: nil, createdAt: .now
        )
        #expect(current.kind == .headache)
        #expect(current.likertSeverity == 2)
    }

    // MARK: - 2. lowStockTriggerDays

    private static func medicationJSON(runwayDays: Int, trigger: String?) -> Data {
        let field = trigger.map { #","lowStockTriggerDays":\#($0)"# } ?? ""
        return Data("""
        {"id":"med-ls","name":"Lisinopril","dose":"5 mg","treatmentClass":"GENERIC","dosesPerUnit":null,\
        "unitsPerDose":1,"active":true,"notificationsEnabled":true,"startsOn":null,"endsOn":null,\
        "oneShot":false,"asNeeded":false,"trackIntake":true,"createdAt":"2026-09-01T08:00:00.000Z",\
        "schedules":[{"id":"s1","medicationId":"med-ls","windowStart":"08:00","windowEnd":"08:00","label":null,\
        "dose":null,"unitsPerDose":null,"resolvedUnitsPerDose":1,"daysOfWeek":null,"timesOfDay":["08:00"],\
        "reminderGraceMinutes":null,"rrule":"FREQ=DAILY","rollingIntervalDays":null,"scheduleType":"SCHEDULED",\
        "cyclicOnWeeks":null,"cyclicOffWeeks":null}],"category":"BLOOD_PRESSURE",\
        "stockDosesRemaining":\(runwayDays),"runwayDays":\(runwayDays),"reorderLeadDays":null\(field)}
        """.utf8)
    }

    private static func medication(runwayDays: Int, trigger: String?) throws -> Medication {
        try JSONDecoder.hlDefault.decode(
            MedicationWireDTO.self,
            from: medicationJSON(runwayDays: runwayDays, trigger: trigger)
        ).toDomain()
    }

    private static func shown(_ medication: Medication, offered: Bool) -> Int? {
        MedicationInventorySection.runwayWithinThreshold(
            medication.runwayDays,
            threshold: MedicationLowStockTrigger.triggerDays(
                for: medication, floor: 7, accountLeadDays: nil, serverTriggerOffered: offered
            )
        )
    }

    @Test("decodes the field, its null and its absence")
    func triggerDecodes() throws {
        #expect(try Self.medication(runwayDays: 20, trigger: "14").lowStockTriggerDays == 14)
        #expect(try Self.medication(runwayDays: 20, trigger: "null").lowStockTriggerDays == nil)
        #expect(try Self.medication(runwayDays: 20, trigger: nil).lowStockTriggerDays == nil)
    }

    @Test("with the key the server's trigger decides, no local recomputation")
    func serverTriggerWins() throws {
        // Local formula for a daily tablet with the defaults: max(7, 10 + 1) = 11.
        let med = try Self.medication(runwayDays: 13, trigger: "14")
        #expect(MedicationLowStockTrigger.triggerDays(
            for: med, floor: 7, accountLeadDays: nil, serverTriggerOffered: false
        ) == 11)
        #expect(MedicationLowStockTrigger.triggerDays(
            for: med, floor: 7, accountLeadDays: nil, serverTriggerOffered: true
        ) == 14)
        #expect(Self.shown(med, offered: true) == 13, "13 <= 14 warns")
        #expect(Self.shown(med, offered: false) == nil, "the local 11 would not")
        // runwayDays == trigger warns (<=).
        #expect(try Self.shown(Self.medication(runwayDays: 14, trigger: "14"), offered: true) == 14)
        #expect(try Self.shown(Self.medication(runwayDays: 15, trigger: "14"), offered: true) == nil)
        // The server's trigger also wins when it is below the local floor.
        let tight = try Self.medication(runwayDays: 6, trigger: "5")
        #expect(Self.shown(tight, offered: true) == nil)
    }

    @Test("with the key a null trigger means the alert is off: nothing warns, even the floor")
    func serverNullTriggerIsOff() throws {
        let med = try Self.medication(runwayDays: 2, trigger: "null")
        #expect(MedicationLowStockTrigger.triggerDays(
            for: med, floor: 7, accountLeadDays: nil, serverTriggerOffered: true
        ) == nil)
        #expect(Self.shown(med, offered: true) == nil)
    }

    @Test("without the key (1.49) the local trigger runs exactly as before, a stray field changes nothing")
    func oldServerUnchanged() throws {
        let plain = try Self.medication(runwayDays: 11, trigger: nil)
        #expect(Self.shown(plain, offered: false) == 11)
        #expect(MedicationLowStockTrigger.triggerDays(
            for: plain, floor: 7, accountLeadDays: nil, serverTriggerOffered: false
        ) == 11)
        let stray = try Self.medication(runwayDays: 11, trigger: "3")
        #expect(Self.shown(stray, offered: false) == 11)
        #expect(MedicationLowStockTrigger.triggerDays(
            for: stray, floor: nil, accountLeadDays: nil, serverTriggerOffered: false
        ) == nil)
    }

    @Test("update path: a cached medication from before the field decodes, the field round-trips")
    func cacheBlobRoundTrip() throws {
        let med = try Self.medication(runwayDays: 9, trigger: "12")
        let data = try JSONEncoder().encode(med)
        #expect(try JSONDecoder().decode(Medication.self, from: data).lowStockTriggerDays == 12)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "lowStockTriggerDays")
        let old = try JSONSerialization.data(withJSONObject: object)
        let restored = try JSONDecoder().decode(Medication.self, from: old)
        #expect(restored.lowStockTriggerDays == nil)
        #expect(restored.runwayDays == 9)
    }

    // MARK: - 3. glucose in the daily briefing

    private let briefingDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601WithFractional
        return decoder
    }()

    @Test("glucose and an unknown sourceMetric decode in findings and signals, no row is dropped")
    func briefingGlucose() throws {
        let json = Data(#"""
        {
            "paragraph": "p",
            "keyFindings": [
                { "tone": "watch", "headline": "Glucose up", "detail": "d", "delta": "+12 mg/dL", "sourceWindow": "7d", "sourceMetric": "glucose" },
                { "tone": "info", "headline": "New", "detail": "d", "sourceWindow": "30d", "sourceMetric": "ketones" },
                { "tone": "good", "headline": "BP steady", "detail": "d", "sourceWindow": "7d", "sourceMetric": "bp" }
            ],
            "signalsOfDay": [
                { "sourceMetric": "glucose", "tone": "watch", "headline": "Higher this morning", "nudge": "Walk after breakfast.", "delta": "+0.8 mmol/L" },
                { "sourceMetric": "ketones", "tone": "info", "headline": "h", "nudge": "n" }
            ]
        }
        """#.utf8)
        let briefing = try briefingDecoder.decode(DailyBriefing.self, from: json)
        #expect(briefing.keyFindings.map(\.sourceMetric) == ["glucose", "ketones", "bp"])
        #expect(briefing.keyFindings.first?.delta == "+12 mg/dL")
        #expect(briefing.signalsOfDay.map(\.sourceMetric) == ["glucose", "ketones"])
        #expect(briefing.signalsOfDay.first?.delta == "+0.8 mmol/L", "the person's unit, verbatim")
    }

    @Test("the digest's top signal takes glucose and an unknown metric")
    func topSignalGlucose() throws {
        let glucose = try JSONDecoder().decode(
            DailyDigest.TopSignal.self,
            from: Data(#"{"sourceMetric":"glucose","tone":"watch","headline":"h","nudge":"n","delta":"+9 mg/dL"}"#.utf8)
        )
        #expect(glucose.sourceMetric == "glucose")
        #expect(glucose.delta == "+9 mg/dL")
        let unknown = try JSONDecoder().decode(
            DailyDigest.TopSignal.self,
            from: Data(#"{"sourceMetric":"ketones","tone":"info","headline":"h","nudge":"n"}"#.utf8)
        )
        #expect(unknown.sourceMetric == "ketones")
    }
}
