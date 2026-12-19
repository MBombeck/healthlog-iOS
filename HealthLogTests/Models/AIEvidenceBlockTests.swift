import Foundation
@testable import HealthLog
import Testing

/// **HealthLog#1761 — the coach's evidence block never reaches a prose the
/// app shows.** The daily briefing on Polish carried a raw
/// `---KEYVALUES--- … ---END---` block inside `dailyBriefing.paragraph`; the
/// app strips it where it decodes server prose, so a briefing that is already
/// stored (cache, saved read) shows clean too.
@Suite("HealthLog#1761 — evidence block stripped from server prose")
struct AIEvidenceBlockTests {
    /// The issue's own sanitized example.
    static let polishBriefing = """
    Dzień dobry
    Krótki akapit z podsumowaniem dnia.

    ---KEYVALUES---
    Kroki: 4200 [kroków/dzień] (ostatnie 7 dni)
    Zapisy snu: 5 [zapisów] (ostatnie 7 dni)
    ---END---
    """

    static let clean = "Dzień dobry\nKrótki akapit z podsumowaniem dnia."

    // MARK: - The rule

    @Test("the issue's briefing loses the block and keeps its paragraph")
    func issueExample() {
        #expect(AIEvidenceBlock.stripped(Self.polishBriefing) == Self.clean)
    }

    @Test("text without a marker comes back unchanged, whitespace and all")
    func untouchedWithoutMarker() {
        let text = "  Ein ganz normaler Absatz.\n\nMit zwei Teilen.  "
        #expect(AIEvidenceBlock.stripped(text) == text)
    }

    @Test("a block without its closing marker runs to the end, as on the server")
    func missingEnd() {
        let text = "Prose first.\n---KEYVALUES---\nSteps: 4200 [steps/day] (last 7 days)"
        #expect(AIEvidenceBlock.stripped(text) == "Prose first.")
    }

    @Test("prose after the block stays, and a stray closing marker goes")
    func proseAroundTheBlock() {
        let middle = "Before.\n\n---KEYVALUES---\nA: 1 [x] (y)\n---END---\n\nAfter."
        #expect(AIEvidenceBlock.stripped(middle) == "Before.\n\nAfter.")
        #expect(AIEvidenceBlock.stripped("Done.\n---END---") == "Done.")
    }

    @Test("a text that is only the block reads as empty")
    func onlyTheBlock() {
        #expect(AIEvidenceBlock.stripped("---KEYVALUES---\nA: 1 [x] (y)\n---END---").isEmpty)
    }

    // MARK: - Where the app reads server prose

    @Test("a stored briefing decodes clean, and stays clean through a cache round trip")
    func storedBriefing() throws {
        let json = try JSONSerialization.data(withJSONObject: ["paragraph": Self.polishBriefing, "keyFindings": []])
        let briefing = try JSONDecoder().decode(DailyBriefing.self, from: json)
        #expect(briefing.paragraph == Self.clean)
        let roundTrip = try JSONDecoder().decode(DailyBriefing.self, from: JSONEncoder().encode(briefing))
        #expect(roundTrip.paragraph == Self.clean)
        #expect(DailyBriefing(paragraph: Self.polishBriefing).paragraph == Self.clean)
    }

    @Test("the briefing card shows clean text, and falls back to the summary when the paragraph was only the block")
    func briefingCardText() {
        let briefing = DailyBriefing(paragraph: Self.polishBriefing)
        #expect(DailyBriefingRead.renderableText(briefing: briefing, summary: nil) == Self.clean)
        let blockOnly = DailyBriefing(paragraph: "---KEYVALUES---\nA: 1 [x] (y)\n---END---")
        #expect(DailyBriefingRead.renderableText(briefing: blockOnly, summary: "Summary.") == "Summary.")
        #expect(DailyBriefingRead.renderableText(briefing: nil, summary: Self.polishBriefing) == Self.clean)
    }

    @Test("the Today lead, the review, the metric assessment and a stored coach reply decode clean")
    func otherProse() throws {
        func object<T: Decodable>(_ type: T.Type, _ fields: [String: Any]) throws -> T {
            try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: fields))
        }
        let lead = try object(DailyDigest.Lead.self, ["text": Self.polishBriefing, "source": "briefing"])
        #expect(lead.text == Self.clean)
        let review = try object(NarrativeDTO.Narrative.self, ["text": Self.polishBriefing])
        #expect(review.text == Self.clean)
        let assessment = try object(MetricStatusDTO.self, ["hasProvider": true, "text": Self.polishBriefing])
        #expect(assessment.text == Self.clean)
        let reply = try object(
            CoachConversationMessageDTO.self,
            ["id": "m1", "role": "assistant", "content": Self.polishBriefing, "createdAt": ""]
        )
        #expect(reply.content == Self.clean)
        // What the person typed is theirs, markers included.
        let typed = try object(
            CoachConversationMessageDTO.self,
            ["id": "m2", "role": "user", "content": Self.polishBriefing, "createdAt": ""]
        )
        #expect(typed.content == Self.polishBriefing)
    }
}
