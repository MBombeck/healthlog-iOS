import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Writing visits (#279): what the form sends against the server's strict
/// schemas, what an edit leaves alone, and how the store shows a write.
@Suite("Visit writes")
struct VisitWriteTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func json(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(value)) as? [String: Any])
    }

    /// A procedure with something filed in every family; one lab result is
    /// withheld by the grant.
    private static let visit = Visit(
        id: "enc_1",
        occurredAt: now,
        status: "DONE",
        kind: "PROCEDURE",
        practitioner: .init(id: "p1", name: "Dr. A", specialty: nil, practice: nil),
        reason: "Anlass",
        outcome: nil,
        bodySite: "Knie",
        laterality: .left,
        links: VisitLinks(
            documents: [.init(id: "d1", label: "Bericht")],
            labResults: [.init(id: "l1")],
            conditions: [.init(id: "e1", label: "Knieschmerz")]
        ),
        related: RelatedLinks([RelatedLink(kind: .medication, recordID: "m1", label: "Naproxen", date: nil)])
    )

    @Test("a new visit with nothing but a time names the time, the status and the kind")
    func leanCreate() throws {
        let body = try Self.json(VisitDraft(at: Self.now).createBody(now: Self.now))
        #expect(Set(body.keys) == ["occurredAt", "status", "kind"])
        #expect(body["status"] as? String == "DONE")
    }

    @Test("a new visit sends what was filled, texts trimmed")
    func fullCreate() throws {
        var draft = VisitDraft(kind: "PROCEDURE", at: Self.now)
        draft.reason = "  eins\nzwei \n"
        draft.bodySite = " Knie "
        draft.laterality = .right
        draft.practitionerId = "p1"
        draft.documentIds = ["d1"]
        draft.medicationIds = ["m1"]
        let body = try Self.json(draft.createBody(now: Self.now))
        #expect(body["reason"] as? String == "eins\nzwei")
        #expect(body["bodySite"] as? String == "Knie")
        #expect(body["laterality"] as? String == "RIGHT")
        #expect(body["documentIds"] as? [String] == ["d1"])
        #expect(body["labResultIds"] == nil)
        // The create schema is strict and has no medications: they ride the
        // links route.
        #expect(!body.keys.contains { $0.lowercased().contains("medication") })
    }

    @Test("an untouched edit sends nothing; a cleared field sends null; unfiling sends the rest of the family")
    func patch() throws {
        var draft = VisitDraft(visit: Self.visit)
        #expect(draft.patch(for: Self.visit).isEmpty)
        #expect(draft.medicationIds == ["m1"])
        draft.reason = " "
        draft.laterality = nil
        draft.practitionerId = nil
        draft.documentIds = []
        let body = try Self.json(draft.patch(for: Self.visit))
        #expect(Set(body.keys) == ["reason", "laterality", "practitionerId", "documentIds"])
        #expect(body["reason"] is NSNull)
        #expect(body["laterality"] is NSNull)
        #expect(body["practitionerId"] is NSNull)
        #expect((body["documentIds"] as? [String])?.isEmpty == true)
    }

    @Test("a record the grant withholds stays filed through an edit")
    func withheldStays() {
        var draft = VisitDraft(visit: Self.visit)
        draft.labResultIds = VisitLinkFamily.toggling("l2", isOn: true, in: draft.labResultIds)
        #expect(draft.patch(for: Self.visit).labResultIds == ["l1", "l2"])
        #expect(VisitLinkFamily.toggling("l1", isOn: false, in: ["l1", "l2"]) == ["l2"])
        #expect(VisitLinkFamily.toggling("l1", isOn: true, in: ["l1"]) == ["l1"])
        let full = (0 ..< VisitLimit.links).map(String.init)
        #expect(VisitLinkFamily.toggling("more", isOn: true, in: full) == full)
    }

    @Test("the medications to file and to take off")
    func medicationChange() {
        var draft = VisitDraft(visit: Self.visit)
        draft.medicationIds = ["m2"]
        let change = draft.medicationChange(from: ["m1"])
        #expect(change.added == ["m2"])
        #expect(change.removed == ["m1"])
    }

    @Test("an edit opens only once everything filed against the visit is known")
    func editable() {
        var visit = Self.visit
        #expect(VisitSheet.editable(visit, related: true) != nil)
        visit.related = nil
        #expect(VisitSheet.editable(visit, related: true) == nil)
        #expect(VisitSheet.editable(visit, related: false) != nil, "a server before 1.43 names no related records")
        visit.links = nil
        #expect(VisitSheet.editable(visit, related: false) == nil)
        #expect(VisitSheet.editable(nil, related: false) == nil)
    }

    @Test("a booked visit asks for no outcome; a procedure asks for its site")
    func shownFields() {
        var draft = VisitDraft(at: Self.now.addingTimeInterval(3600))
        #expect(draft.isPlanned(isEditing: false, now: Self.now))
        draft.status = "PLANNED"
        #expect(draft.isPlanned(isEditing: true, now: Self.now))
        draft.status = "DONE"
        #expect(!draft.isPlanned(isEditing: true, now: Self.now))
        #expect(!draft.showsBodySite)
        draft.kind = "PROCEDURE"
        #expect(draft.showsBodySite)
        #expect(VisitDraft(visit: Self.visit).showsBodySite)
    }

    @Test("a booked visit whose time has come asks for its outcome, whatever its status still says")
    func bookedAndOver() {
        var draft = VisitDraft(at: Self.now.addingTimeInterval(-86400))
        draft.status = "PLANNED"
        #expect(!draft.isPlanned(isEditing: true, now: Self.now))
        draft.occurredAt = Self.now
        #expect(!draft.isPlanned(isEditing: true, now: Self.now), "it starts now")
    }

    @Test("the kinds: no procedure before 1.40, and always the visit's own")
    func kinds() {
        #expect(!VisitChoices.kinds(keeping: "OTHER", procedures: false).contains("PROCEDURE"))
        #expect(VisitChoices.kinds(keeping: "PROCEDURE", procedures: false).contains("PROCEDURE"))
        #expect(VisitChoices.kinds(keeping: "SOMETHING_NEW", procedures: true).last == "SOMETHING_NEW")
    }

    @Test("the times the picker offers hold the visit's own")
    func pickerRange() {
        let old = Date(timeIntervalSince1970: -5_000_000_000)
        #expect(VisitsPresentation.pickerRange(keeping: old, now: Self.now).contains(old))
        #expect(VisitsPresentation.pickerRange(keeping: Self.now, now: Self.now).contains(Self.now.addingTimeInterval(86400 * 365)))
    }

    // MARK: - Reads beside the list

    @Test("the suggestion: one is chosen ahead, of several none, none is none")
    func suggestions() throws {
        func decode(_ text: String) throws -> VisitSuggestions {
            try JSONDecoder.hlDefault.decode(VisitSuggestions.self, from: Data(text.utf8))
        }
        let row = #"{"id":"v1","occurredAt":"2026-12-20T09:00:00.000Z","status":"DONE","kind":"ROUTINE","practitionerName":"Dr. A"}"#
        let one = try decode(#"{"kind":"one","encounter":\#(row)}"#)
        #expect(one.preselected == "v1")
        #expect(one.candidates.map(\.practitionerName) == ["Dr. A"])
        let many = try decode(#"{"kind":"many","encounters":[\#(row),{"id":"broken"}]}"#)
        #expect(many.candidates.map(\.id) == ["v1"])
        #expect(many.preselected == nil)
        #expect(try decode(#"{"kind":"none"}"#) == .none)
        #expect(try decode(#"{"kind":"later"}"#) == .none)
    }

    @Test("related records: the server's list, else the visit's own links without the withheld ones")
    func related() {
        #expect(VisitsPresentation.related(Self.visit).map(\.recordID) == ["m1"])
        var old = Self.visit
        old.related = nil
        #expect(VisitsPresentation.related(old).map(\.recordID) == ["d1", "e1"])
    }

    @Test("a row keeps what only the read of one visit knows")
    func adopting() {
        let row = Visit(id: "enc_1", occurredAt: Self.now, reason: "neu")
        let merged = row.adopting(Self.visit)
        #expect(merged.reason == "neu")
        #expect(merged.links == Self.visit.links)
        #expect(merged.related == Self.visit.related)
        #expect(Visit(id: "other", occurredAt: Self.now).adopting(Self.visit).links == nil)
    }

    @Test("a visit survives the round trip through the cache with its links")
    func cacheRoundTrip() throws {
        let data = try JSONEncoder.hlDefault.encode(Self.visit)
        #expect(try JSONDecoder.hlDefault.decode(Visit.self, from: data) == Self.visit)
    }

    @Test("a procedure reads as its site and side, else as who the visit was with")
    func procedureWording() {
        #expect(VisitsPresentation.procedureTitle(Self.visit).hasPrefix("Knie, "))
        let bare = Visit(id: "x", occurredAt: Self.now, practitioner: .init(name: "Dr. A", specialty: nil, practice: nil))
        #expect(VisitsPresentation.procedureTitle(bare) == "Dr. A")
        #expect(!VisitsScreen.showsProcedures([bare], knowsProcedures: true))
        #expect(VisitsScreen.showsProcedures([Self.visit], knowsProcedures: true))
        #expect(!VisitsScreen.showsProcedures([Self.visit], knowsProcedures: false))
    }

    @Test("the picker's search holds every word, without accents")
    func optionSearch() {
        let options = [
            VisitLinkOption(id: "1", title: "Hämoglobin", detail: "12.11.2026"),
            VisitLinkOption(id: "2", title: "Kreatinin", detail: "12.11.2026")
        ]
        #expect(VisitLinkOption.matching("hamo 12.11", in: options).map(\.id) == ["1"])
        #expect(VisitLinkOption.matching(" ", in: options).count == 2)
        #expect(VisitLinkOption.matching("zink", in: options).isEmpty)
    }

    // MARK: - Questions (#311)

    @Test("without the server's key no question shows and none is asked for")
    func questionsClosed() {
        let planned = Visit(id: "v", occurredAt: Self.now, status: "PLANNED", questions: [VisitQuestion(text: "Creme täglich?")])
        #expect(!VisitQuestionsCard.isShown(for: planned, canEdit: true, isOpen: false))
        #expect(VisitQuestionsCard.isShown(for: planned, canEdit: false, isOpen: true))
        let empty = Visit(id: "v", occurredAt: Self.now, status: "PLANNED")
        #expect(VisitQuestionsCard.isShown(for: empty, canEdit: true, isOpen: true))
        #expect(!VisitQuestionsCard.isShown(for: empty, canEdit: false, isOpen: true))
        let done = Visit(id: "v", occurredAt: Self.now, status: "DONE")
        #expect(!VisitQuestionsCard.isShown(for: done, canEdit: true, isOpen: true))
    }

    @Test("the list of questions: add at the end, tick, take out; blanks and a full list change nothing")
    func questionEdits() {
        let list = VisitQuestionList.adding(" Zweite? ", to: [VisitQuestion(text: "Erste?")])
        #expect(list.map(\.text) == ["Erste?", "Zweite?"])
        #expect(VisitQuestionList.toggling(1, in: list).map(\.done) == [false, true])
        #expect(VisitQuestionList.removing(0, from: list).map(\.text) == ["Zweite?"])
        #expect(VisitQuestionList.adding("  ", to: list) == list)
        #expect(VisitQuestionList.toggling(9, in: list) == list)
        let full = Array(repeating: VisitQuestion(text: "x"), count: VisitQuestionsContract.limit)
        #expect(VisitQuestionList.adding("mehr", to: full) == full)
    }

    // MARK: - Permissions

    @Test("the owner may do everything")
    func ownerPermissions() {
        let owner = VisitPermissions.owner
        #expect(owner.canAdd && owner.canManage && owner.canFileDirectly)
        #expect(VisitLinkFamily.allCases.allSatisfy { $0.isAllowed(by: owner, related: true) })
        #expect(!VisitLinkFamily.medications.isAllowed(by: owner, related: false))
    }
}

/// The store around those writes, against the mocked server.
@Suite("Visit store writes", .serialized, .mockURLSession)
@MainActor
struct VisitStoreWriteTests {
    private nonisolated static let day = Date(timeIntervalSince1970: 1_800_000_000)

    private static func makeStore(undo: UndoCoordinator? = nil, allowed: Bool = true) -> VisitsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let store = VisitsStore(
            repository: VisitsRepository(api: api),
            undo: undo,
            now: { day },
            writesAllowed: { allowed }
        )
        store.seedForTesting(VisitList(past: [Visit(id: "a", occurredAt: day.addingTimeInterval(-60), status: "DONE")]))
        return store
    }

    /// Answers every request with `status` and `data`, and keeps what went out.
    private static func answer(_ status: Int, _ data: String) -> Sent {
        let sent = Sent()
        MockURLProtocol.install { request in
            sent.note("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":\#(data),"error":null}"#.utf8))
        }
        return sent
    }

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        func note(_ line: String) {
            lock.withLock { lines.append(line) }
        }

        var all: [String] {
            lock.withLock { lines }
        }
    }

    @Test("a filed visit joins the list where its time puts it")
    func create() async {
        let store = Self.makeStore()
        let sent = Self.answer(201, #"{"id":"b","occurredAt":"2030-01-01T09:00:00.000Z","status":"PLANNED","kind":"ROUTINE"}"#)
        let saved = await store.create(VisitDraft(at: Self.day).createBody(), attempt: CreateAttempt())
        #expect(saved?.id == "b")
        #expect(store.upcoming.map(\.id) == ["b"])
        #expect(store.past.map(\.id) == ["a"])
        #expect(sent.all == ["POST /api/encounters"])
    }

    @Test("a refusal keeps the list and says why; the demo sends nothing")
    func refused() async {
        let store = Self.makeStore()
        _ = Self.answer(422, "null")
        #expect(await store.create(VisitDraft(at: Self.day).createBody(), attempt: CreateAttempt()) == nil)
        #expect(store.lastError == String(localized: "visit.form.saveFailed"))
        #expect(store.all.map(\.id) == ["a"])
        let demo = Self.makeStore(allowed: false)
        let sent = Self.answer(201, "null")
        #expect(await demo.create(VisitDraft(at: Self.day).createBody(), attempt: CreateAttempt()) == nil)
        #expect(sent.all.isEmpty)
    }

    @Test("a delete goes at once, offers its way back, and comes back when refused")
    func delete() async throws {
        let undo = UndoCoordinator()
        let store = Self.makeStore(undo: undo)
        let visit = try #require(store.visit(id: "a"))
        _ = Self.answer(409, "null")
        #expect(await store.delete(visit) == false)
        #expect(store.all.map(\.id) == ["a"])
        #expect(undo.current == nil)
        let sent = Self.answer(200, #"{"deleted":true}"#)
        #expect(await store.delete(visit))
        #expect(store.isEmpty)
        #expect(sent.all == ["DELETE /api/encounters/a"])
        #expect(undo.current?.message == String(localized: "visits.deleted"))
    }

    @Test("a visit deleted elsewhere leaves the list when it is read; a failed read keeps it")
    func refresh() async {
        let store = Self.makeStore()
        _ = Self.answer(409, "null")
        #expect(await store.refresh(id: "a") == .failed)
        #expect(store.visit(id: "a") != nil)
        _ = Self.answer(404, "null")
        #expect(await store.refresh(id: "a") == .gone)
        #expect(store.visit(id: "a") == nil)
    }

    @Test("an edited visit deleted elsewhere leaves the list; another refusal keeps it")
    func updateOfAMissingVisit() async throws {
        let store = Self.makeStore()
        let visit = try #require(store.visit(id: "a"))
        var draft = VisitDraft(visit: visit)
        draft.reason = "Control"
        _ = Self.answer(422, "null")
        #expect(await store.update(visit, draft.patch(for: visit)) == nil)
        #expect(store.visit(id: "a") != nil)
        _ = Self.answer(404, "null")
        #expect(await store.update(visit, draft.patch(for: visit)) == nil)
        #expect(store.visit(id: "a") == nil)
        #expect(store.lastError == String(localized: "visits.notFound"))
    }
}
