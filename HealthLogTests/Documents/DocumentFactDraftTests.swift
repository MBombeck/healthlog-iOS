import Foundation
@testable import HealthLog
import Testing

/// #291: what the review sends for one fact. Nothing goes out that the
/// person did not decide, and a correction never costs what the document says
/// beside it.
@Suite("Document review: one fact")
struct DocumentFactDraftTests {
    private let today = Date(timeIntervalSince1970: 1_797_163_200) // 2026-12-13 12:00 UTC

    private func fact(
        _ type: ExtractedFactType = .observation,
        needsReview: Bool = false,
        data: [String: HLJSONValue] = [
            "label": .string("Hämoglobin"), "value": .number(13.256789), "unit": .string("g/dL"),
            "code": .string("718-7"), "codeSystem": .string("LOINC"), "referenceText": .string("12,0 - 16,0"),
            "effectiveDate": .string("2026-10-21")
        ],
        anchored: Bool = true,
        biomarkerId: String? = nil
    ) -> ExtractedFact {
        ExtractedFact(
            id: "f1", factType: type, status: .pending, confidence: 0.9, needsReview: needsReview,
            data: data,
            provenance: ExtractedFactProvenance(sourceText: "Hb 13,3", anchored: anchored, page: nil, confidence: 0.9),
            committedRecordId: nil, committedRecordType: nil, biomarkerId: biomarkerId
        )
    }

    private func draft(_ fact: ExtractedFact, documentDay: String? = "2026-10-20") -> DocumentFactDraft {
        DocumentFactDraft(fact: fact, documentDay: documentDay, today: today)
    }

    // MARK: - Where a fact starts

    @Test("Only a clearly read lab value starts on take over")
    func startingDecision() {
        #expect(draft(fact()).decision == .approve)
        #expect(draft(fact(needsReview: true)).decision == .later)
        #expect(draft(fact(data: ["label": .string("CRP"), "value": .number(3)])).decision == .later, "no unit, not complete")
        #expect(draft(fact(.condition, data: ["label": .string("Asthma")])).decision == .later)
        #expect(draft(fact(.medicationStatement, data: ["name": .string("Lisinopril")])).decision == .later)
        #expect(DocumentFactDraft(fact: fact(), documentDay: nil, mixesSamples: true, today: today).decision == .later)
    }

    @Test("A value no words of the document stand behind starts open and asks to be compared")
    func unanchoredStartsOpen() {
        let picture = fact(anchored: false)
        #expect(draft(picture).decision == .later)
        #expect(draft(picture).needsCheck)
        #expect(picture.quote == nil, "an unproven quote is not shown as the document's words")
        #expect(fact().quote == "Hb 13,3")
        #expect(!draft(fact()).needsCheck)
    }

    @Test("An answer without the field has not shown that the words are the document's")
    func missingAnchor() throws {
        let old = try JSONDecoder().decode(
            ExtractedFactProvenance.self, from: Data(#"{"sourceText":"CRP 3","page":null,"confidence":0.9}"#.utf8)
        )
        #expect(!old.anchored)
    }

    @Test("The name as read stands beside a marker of another name, unless the quote says it")
    func printedName() {
        #expect(LabScanStore.printedName("CRP hs", shown: "CRP", quote: "") == "CRP hs")
        #expect(LabScanStore.printedName("CRP hs", shown: "CRP", quote: "CRP hs 3 mg/L") == nil)
        #expect(LabScanStore.printedName("CRP", shown: "CRP", quote: "") == nil)
    }

    @Test("A fact left open sends no decision, so it is never discarded in silence")
    func openIsNotDiscarded() {
        var open = draft(fact())
        open.decision = .later
        #expect(open.wireDecision() == nil)
        open.decision = .reject
        #expect(open.wireDecision() == DocumentFactDecision(factId: "f1", action: .reject))
    }

    // MARK: - Corrections

    @Test("An untouched clear fact needs no correction")
    func untouchedSendsNothing() {
        #expect(draft(fact()).correction == nil)
        #expect(!draft(fact()).isTouched)
    }

    @Test("Changing the name keeps the code, the range and every digit of the value")
    func correctionKeepsTheRest() throws {
        var changed = draft(fact())
        changed.fields.name = " Hb "
        let sent = try #require(changed.correction)
        #expect(sent["label"] == .string("Hb"))
        #expect(sent["factType"] == .string("OBSERVATION"))
        #expect(sent["value"] == .number(13.256789))
        #expect(sent["code"] == .string("718-7"))
        #expect(sent["codeSystem"] == .string("LOINC"))
        #expect(sent["referenceText"] == .string("12,0 - 16,0"))
        #expect(sent["effectiveDate"] == .string("2026-10-21"))
    }

    @Test("An unsure fact is vouched for even when nothing was changed")
    func unsureIsAlwaysSent() throws {
        var unsure = draft(fact(needsReview: true))
        unsure.decision = .approve
        #expect(unsure.showsFields)
        let sent = try #require(unsure.correction)
        #expect(sent["value"] == .number(13.256789))
        #expect(sent["valueText"] == .null)
    }

    @Test("A result is a number or words, never both")
    func numberOrWords() throws {
        var words = draft(fact())
        words.fields.resultType = .qualitative
        words.fields.valueText = "negativ"
        let sentWords = try #require(words.correction)
        #expect(sentWords["value"] == .null)
        #expect(sentWords["valueText"] == .string("negativ"))

        var number = draft(fact(data: ["label": .string("Protein"), "valueText": .string("positiv")]))
        #expect(number.fields.resultType == .qualitative)
        #expect(number.missing == nil)
        number.fields.resultType = .numeric
        #expect(number.missing == .content)
        number.fields.value = "30"
        #expect(number.missing == .unit)
        number.fields.unit = "mg/dL"
        #expect(number.missing == nil)
        let sentNumber = try #require(number.correction)
        #expect(sentNumber["value"] == .number(30))
        #expect(sentNumber["valueText"] == .null)
        #expect(sentNumber["unit"] == .string("mg/dL"))
    }

    // MARK: - The day

    @Test("A lab value without a day shows the report's day and leaves it to the server")
    func dayFallsBackToTheDocument() {
        let undated = draft(fact(data: ["label": .string("CRP"), "value": .number(3), "unit": .string("mg/L")]))
        #expect(DocumentDetailScreen.formatDay(undated.fields.day) == "2026-10-20")
        #expect(undated.correction == nil)
    }

    @Test("A server that would file an undated value under today is sent the day that was shown")
    func dayIsSentToAnOlderServer() {
        let undated = fact(data: ["label": .string("CRP"), "value": .number(3), "unit": .string("mg/L")])
        let older = DocumentFactDraft(fact: undated, documentDay: "2026-10-20", filesUndatedByDocument: false, today: today)
        #expect(older.correction?["effectiveDate"] == .string("2026-10-20"))
        #expect(older.correction?["value"] == .number(3))
        let dated = DocumentFactDraft(fact: fact(), documentDay: "2026-10-20", filesUndatedByDocument: false, today: today)
        #expect(dated.correction == nil, "a day of its own is kept as it is")
    }

    @Test("Only a server known to date by the document is trusted with it", arguments: [
        ("1.46.1", false), ("1.46.2", true), ("1.50.2", true), (nil, false)
    ] as [(String?, Bool)])
    func whichServersDateByTheDocument(version: String?, expected: Bool) throws {
        let suite = "fact-draft-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if let version { defaults.set(version, forKey: KnownServerVersion.defaultsKey) }
        #expect(DocumentsRepository.filesUndatedByDocument(defaults: defaults) == expected)
    }

    @Test("A correction the server took is what the next one is measured against")
    func rebaseKeepsWhatWasEntered() {
        var row = draft(fact())
        row.fields.value = "14"
        var stored = fact().data
        stored["value"] = .number(14)
        row.rebase(on: fact(data: stored))
        #expect(row.correction == nil, "the server holds it already")
        #expect(row.fields.value == "14")
        row.fields.value = "13.2"
        #expect(row.correction?["value"] != nil, "back to the first number is a change again")
    }

    @Test("A picked day is sent under the key of its kind; a medication has none")
    func pickedDay() throws {
        var condition = draft(fact(.condition, data: ["label": .string("Asthma"), "onsetDate": .null]))
        condition.fields.day = try #require(DocumentDetailScreen.parseDay("2020-03-01"))
        #expect(condition.correction?["onsetDate"] == .string("2020-03-01"))
        #expect(DocumentFactDraft.dayKey(.medicationStatement) == nil)
    }

    // MARK: - The marker

    @Test("Only a marker the person chose is named; another sample's name is not remembered")
    func markerChoice() {
        var found = draft(fact(biomarkerId: "bm-hb"))
        #expect(found.wireDecision()?.biomarkerId == nil, "the server finds its own match again")
        found.fields.biomarkerId = "bm-other"
        #expect(found.correction == nil, "the marker travels with the decision")
        #expect(found.wireDecision()?.biomarkerId == "bm-other")
        #expect(found.wireDecision()?.rememberAlias == nil)
        #expect(found.wireDecision(joinsSamples: true)?.rememberAlias == false)
    }
}
