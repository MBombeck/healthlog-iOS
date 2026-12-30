import Foundation
@testable import HealthLog
import Testing

/// The address book (#279): what the form sends, how an entry reads, and
/// what a known practice fills in.
@Suite("Address book")
struct PractitionersTests {
    private static func json(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(value)) as? [String: Any])
    }

    private static let entry = PractitionerEntry(
        id: "p1", name: "Dr. Weber", specialty: "Dermatologie", practice: "Hautpraxis am Markt", location: "Markt 1", phone: "0234 1"
    )

    @Test("a create names only what is filled")
    func create() throws {
        var draft = PractitionerDraft()
        #expect(draft.createBody() == nil)
        draft.name = " Dr. Weber "
        draft.phone = "0234 1"
        let body = try Self.json(#require(draft.createBody()))
        #expect(Set(body.keys) == ["name", "phone"])
        #expect(body["name"] as? String == "Dr. Weber")
    }

    @Test("a practice alone becomes the name and is not repeated")
    func practiceAlone() throws {
        var draft = PractitionerDraft()
        draft.practice = "Praxis Nord"
        #expect(draft.canSave)
        let body = try Self.json(#require(draft.createBody()))
        #expect(Set(body.keys) == ["name"])
        #expect(body["name"] as? String == "Praxis Nord")
    }

    @Test("an edit sends what changed and clears with null")
    func patch() throws {
        let original = PractitionerDraft(entry: Self.entry)
        #expect(original.patch(from: original).isEmpty)
        var draft = original
        draft.specialty = ""
        draft.note = "Parken im Hof"
        let body = try Self.json(draft.patch(from: original))
        #expect(Set(body.keys) == ["specialty", "note"])
        #expect(body["specialty"] is NSNull)
    }

    @Test("a known practice fills address and phone into the empty fields only")
    func knownPractice() {
        let known = [PractitionerSuggestions.Practice(practice: "Praxis Nord", location: "Nordstr. 1", phone: "0234 9")]
        var draft = PractitionerDraft()
        draft.phone = "0234 5"
        draft.setPractice("praxis nord", known: known)
        #expect(draft.practice == "praxis nord")
        #expect(draft.location == "Nordstr. 1")
        #expect(draft.phone == "0234 5")
        draft.setPractice("Praxis Nord Ost", known: known)
        #expect(draft.location == "Nordstr. 1")
    }

    @Test("an entry reads as name over specialty and practice; the practice is not said twice")
    func wording() {
        #expect(PractitionerWording.title(Self.entry) == "Dr. Weber")
        #expect(PractitionerWording.detail(Self.entry) == "Dermatologie, Hautpraxis am Markt")
        let practice = PractitionerEntry(id: "p2", name: nil, practice: "Praxis Nord")
        #expect(PractitionerWording.title(practice) == "Praxis Nord")
        #expect(PractitionerWording.detail(practice) == nil)
    }

    @Test("the search looks through name, practice and specialty")
    func search() {
        let other = PractitionerEntry(id: "p2", name: "Dr. Brandt", specialty: "Allgemeinmedizin")
        #expect(PractitionerWording.matching("markt derma", in: [Self.entry, other]).map(\.id) == ["p1"])
        #expect(PractitionerWording.matching("", in: [Self.entry, other]).count == 2)
    }

    @Test("a deleted entry leaves a new choice, and stays on the record that already names it")
    func choiceAfterDelete() {
        #expect(PractitionerEntry.choice("p1", afterDeleting: "p1", original: nil) == nil)
        #expect(PractitionerEntry.choice("p1", afterDeleting: "p1", original: "p2") == nil)
        #expect(PractitionerEntry.choice("p1", afterDeleting: "p1", original: "p1") == "p1")
        #expect(PractitionerEntry.choice("p2", afterDeleting: "p1", original: "p1") == "p2")
        #expect(PractitionerEntry.choice(nil, afterDeleting: "p1", original: "p1") == nil)
    }

    @Test("a series lets go of a deleted entry in both places, except where it already names it")
    func seriesAfterDelete() throws {
        var new = TreatmentSeriesDraft()
        new.prescriberId = "p1"
        new.performerId = "p1"
        new.forgetPractitioner("p1", editing: nil)
        #expect(new.prescriberId == nil)
        #expect(new.performerId == nil)
        let series = try JSONDecoder.hlDefault.decode(
            TreatmentSeriesDTO.self,
            from: Data(#"{"id":"s1","title":"Physio","prescriber":{"id":"p1","name":"Dr. A"}}"#.utf8)
        )
        var edit = TreatmentSeriesDraft(editing: series)
        edit.performerId = "p1"
        edit.forgetPractitioner("p1", editing: series)
        #expect(edit.prescriberId == "p1")
        #expect(edit.performerId == nil)
        #expect(edit.patch(against: series).isEmpty, "the series keeps the name it has")
    }

    @Test("a page decodes with one unreadable entry left out, by name")
    func page() throws {
        let data = Data(#"[{"id":"b","name":"Zahn"},{"name":"ohne Id"},{"id":"a","name":"Auge","phone":null}]"#.utf8)
        let page = try JSONDecoder.hlDefault.decode(PractitionerEntryPage.self, from: data)
        #expect(PractitionersStore.sorted(page.entries).map(\.id) == ["a", "b"])
        #expect(page.rowCount == 3, "the next page starts behind every row")
    }
}
