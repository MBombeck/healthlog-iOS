import Foundation
@testable import HealthLog
import Testing

/// The open questions of a visit in the report made for it (#311): ticked
/// in sight, and named by the visit, whatever the period is.
@MainActor
@Suite("Visit questions in the report", .serialized, .mockURLSession)
struct VisitQuestionReportTests {
    private static let visitID = "cmy37ft6m00e017zkmem6qh0f"
    private static let now = ISO8601DateFormatter().date(from: "2027-01-05T10:00:00Z") ?? .distantPast
    private static let window: ReportWindow = {
        guard let window = ReportWindow(from: "2026-10-03", to: "2027-01-14") else { preconditionFailure("fixture window") }
        return window
    }()

    private static func visit(_ id: String = visitID, _ questions: [VisitQuestion]? = [.init(id: "b", text: "B")]) -> EncounterDTO {
        EncounterDTO(id: id, occurredAt: now.addingTimeInterval(86400), questions: questions)
    }

    @Test("a report and a link name the visit as the server's examples do")
    func bodies() throws {
        let selection = ReportSelection(leaves: ["PATIENT_IDENTITY", "VISIT_QUESTIONS"])
        let report = HealthRecordExportRequest(format: .pdf, selection: selection, range: .init(days: 90), encounterId: Self.visitID)
        #expect(try Contract151.matches(JSONEncoder.hlDefault.encode(report), "visitq/export-health-record.post-visit"))
        let link = CreateShareLinkBody(
            label: "Practice", rangeStart: "2026-09-26T16:28:23.579Z", rangeEnd: nil,
            expiresAt: "2027-01-08T16:28:23.579Z", selection: selection, encounterId: Self.visitID
        )
        var sent = try #require(JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(link)) as? [String: Any])
        // The app names the open end, the example leaves it out.
        #expect(sent.removeValue(forKey: "rangeEnd") is NSNull)
        #expect(try Contract151.matches(JSONSerialization.data(withJSONObject: sent), "visitq/share-links.post-visit"))
    }

    @Test("a visit that is gone is said in the app's own words", arguments: [
        "visitq/export-health-record.post-visit-unknown", "visitq/share-links.post-visit-unknown"
    ])
    func gone(name: String) async throws {
        let refusal = try Contract151.refusal(name, status: 422)
        #expect(refusal.userFacingDescription == String(localized: "visits.notFound"))
        let store = await makeStore(leaves: ["VISIT_QUESTIONS"])
        store.offerVisitQuestions(of: Self.visit())
        #expect(store.dropsReportVisit(after: refusal))
        #expect(store.visitQuestionsEncounterID == nil)
        #expect(!store.dropsReportVisit(after: HLError.offline))
    }

    private func makeStore(
        leaves: [String],
        form: UnifiedSharingStore.OutputForm = .zip,
        isOpen: Bool = true
    ) async -> UnifiedSharingStore {
        MockURLProtocol.install { request in
            request.url?.path == "/api/meta/capabilities"
                ? SharingWire.jsonOK(request, SharingWire.capabilitiesJSON(leaves: leaves))
                : SharingWire.jsonOK(request, #"{"profile":null}"#)
        }
        let api = SharingWire.makeAPI()
        let store = UnifiedSharingStore(
            profile: ReportSelectionStore(
                capabilities: ServerCapabilitiesRepository(api: api),
                profiles: ReportSelectionRepository(api: api)
            ),
            form: form,
            now: { Self.now },
            calendar: ProfileDay.calendar(),
            areVisitQuestionsOpen: { isOpen }
        )
        store.presetWindow(Self.window)
        await store.load()
        return store
    }

    @Test("opened from the visit it is ticked and named on every output, and the period stays what it was")
    func offered() async throws {
        let store = await makeStore(leaves: ["MEDICATION_LIST", "VISIT_QUESTIONS"])
        store.offerVisitQuestions(of: Self.visit())
        #expect(store.chosen == ["VISIT_QUESTIONS"])
        let package = try #require(store.packageRequest())
        #expect(package.encounterId == Self.visitID)
        #expect(package.range?.endDate == ReportWindow.instant(Self.now))
        store.setOutputForm(.pdf)
        #expect(store.pdfArguments(locale: "de")?.encounterID == Self.visitID)
        store.setOutputForm(.link)
        store.linkLabel = "Praxis"
        let link = try #require(store.shareLinkBody())
        #expect(link.encounterId == Self.visitID)
        #expect(link.rangeEnd == nil)
        store.chooseLookBack(90)
        #expect(store.shareLinkBody()?.encounterId == Self.visitID, "another period, the same visit")
        store.toggle("VISIT_QUESTIONS")
        store.toggle("MEDICATION_LIST")
        #expect(store.shareLinkBody() != nil)
        #expect(store.shareLinkBody()?.encounterId == nil)
    }

    @Test("a server without the entry or without the key is sent neither", arguments: [true, false])
    func notListed(isOpen: Bool) async {
        let store = await makeStore(leaves: isOpen ? ["MEDICATION_LIST"] : ["MEDICATION_LIST", "VISIT_QUESTIONS"], isOpen: isOpen)
        store.offerVisitQuestions(of: Self.visit())
        #expect(store.chosen.isEmpty)
        store.selectAll()
        store.takeReportVisits([Self.visit()])
        #expect(store.packageRequest() != nil)
        #expect(store.packageRequest()?.encounterId == nil)
    }

    @Test("from the general door the soonest visit with open questions stands, and another can be chosen")
    func generalDoor() async {
        let store = await makeStore(leaves: ["VISIT_QUESTIONS"])
        store.takeReportVisits([
            Self.visit("ticked", [.init(id: "a", text: "A", done: true)]), Self.visit("unread", nil),
            Self.visit("first"), Self.visit("second")
        ])
        #expect(store.visitQuestionsEncounterID == nil, "nothing is ticked by itself")
        store.toggle("VISIT_QUESTIONS")
        #expect(store.reportVisits.map(\.id) == ["first", "second"])
        #expect(store.visitQuestionsEncounterID == "first")
        store.reportVisitID = "second"
        #expect(store.packageRequest()?.encounterId == "second")
    }

    @Test("the visit the report was opened from stays chosen when the others arrive")
    func openedFromVisit() async {
        let store = await makeStore(leaves: ["VISIT_QUESTIONS"])
        store.offerVisitQuestions(of: Self.visit("mine"))
        store.takeReportVisits([Self.visit("first"), Self.visit("second")])
        #expect(store.visitQuestionsEncounterID == "mine")
        #expect(store.reportVisits.map(\.id) == ["mine", "first", "second"])
    }

    @Test("both report entries read as words in every language")
    func leafNames() {
        #expect(ReportLeafDisplay.label(for: "VISIT_QUESTIONS") != ReportLeafDisplay.humanized("VISIT_QUESTIONS"))
        #expect(ReportLeafDisplay.label(for: "MEDICATION_SIDE_EFFECTS") != ReportLeafDisplay.humanized("MEDICATION_SIDE_EFFECTS"))
    }
}
