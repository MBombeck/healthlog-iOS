import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The emergency profile in About me (#280): what the server's answer
/// shows, what an edit sends (only the change, never a text nobody touched),
/// and when the page shows no card.
@Suite("EmergencyProfile (#280)", .serialized, .mockURLSession)
@MainActor
struct EmergencyProfileTests {
    private static let stored = EmergencyProfile(
        bloodType: .oPositive,
        organDonor: .yes,
        contacts: .text("Alex, 0151"),
        implants: .empty,
        note: .unreadable
    )

    private nonisolated static let storedJSON = """
    {"bloodType":"O_POS","organDonor":"YES","advanceDirective":null,"contacts":" Alex, 0151 ",\
    "contactsUnreadable":false,"implants":null,"implantsUnreadable":false,"note":null,"noteUnreadable":true}
    """

    private func makeRepository() -> EmergencyProfileRepository {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.2",
            buildNumber: "1"
        )
        return EmergencyProfileRepository(
            api: APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        )
    }

    private nonisolated static func answer(_ req: URLRequest, status: Int = 200, _ data: String) -> (HTTPURLResponse, Data) {
        let body = status == 200 ? #"{"data":\#(data),"error":null}"# : #"{"data":null,"error":"refused"}"#
        return (
            HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
            Data(body.utf8)
        )
    }

    private func object(_ patch: EmergencyProfilePatch) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any])
    }

    // MARK: - Decoding and wording

    @Test("The server's answer decodes; an unreadable text is not an empty one")
    func decodes() throws {
        let profile = try JSONDecoder().decode(EmergencyProfile.self, from: Data(Self.storedJSON.utf8))
        #expect(profile == Self.stored)
    }

    @Test("A value of a later server is kept apart and offered in its picker, never dropped")
    func unknownValue() throws {
        let profile = try JSONDecoder().decode(EmergencyProfile.self, from: Data(#"{"bloodType":"RH_NULL"}"#.utf8))
        #expect(profile.bloodType == .unrecognized)
        #expect(EmergencyProfileCopy.choices(EmergencyBloodType.choices, stored: profile.bloodType).last == .unrecognized)
        #expect(EmergencyProfileCopy.choices(EmergencyBloodType.choices, stored: .aPositive) == EmergencyBloodType.choices)
        #expect(EmergencyProfileDraft(profile).patch(from: profile).isEmpty)
    }

    @Test("Rows: a missing fact has no value, an unreadable text says so")
    func rows() {
        let rows = EmergencyProfileCopy.rows(Self.stored)
        #expect(rows.count == 6)
        #expect(rows[2].value == nil)
        #expect(rows[3].value == "Alex, 0151")
        #expect(rows[4].value == nil)
        #expect(rows[5].value == String(localized: "anamnesis.state.unreadable"))
    }

    // MARK: - The write

    @Test("An untouched draft sends nothing, the unreadable text included")
    func untouched() {
        #expect(EmergencyProfileDraft(Self.stored).patch(from: Self.stored).isEmpty)
    }

    @Test("Only the changed fields travel; a cleared one as null")
    func changedFieldsOnly() throws {
        var draft = EmergencyProfileDraft(Self.stored)
        draft.bloodType = nil
        draft.contacts = "   "
        draft.implants = " Herzschrittmacher \n"
        let body = try object(draft.patch(from: Self.stored))
        #expect(Set(body.keys) == ["bloodType", "contacts", "implants"])
        #expect(body["bloodType"] is NSNull)
        #expect(body["contacts"] is NSNull)
        #expect(body["implants"] as? String == "Herzschrittmacher")
    }

    @Test("A new text replaces the unreadable one")
    func replacesUnreadable() {
        var draft = EmergencyProfileDraft(Self.stored)
        draft.note = "Neu"
        #expect(draft.patch(from: Self.stored).note == .set("Neu"))
    }

    // MARK: - Store

    @Test("A save shows the server's answer and tells the Wallet card")
    func save() async {
        MockURLProtocol.install { req in
            req.httpMethod == "PATCH"
                ? Self.answer(req, #"{"bloodType":"A_NEG","organDonor":"YES"}"#)
                : Self.answer(req, Self.storedJSON)
        }
        var changes = 0
        let store = EmergencyProfileStore(repository: makeRepository()) { changes += 1 }
        await store.load()
        var draft = EmergencyProfileDraft(Self.stored)
        draft.bloodType = .aNegative
        let saved = await store.save(draft)
        #expect(saved)
        #expect(changes == 1)
        #expect(store.profile?.bloodType == .aNegative)
    }

    @Test("A refused save keeps the profile and says why")
    func refusedSave() async {
        MockURLProtocol.install { req in
            req.httpMethod == "PATCH" ? Self.answer(req, status: 422, "") : Self.answer(req, Self.storedJSON)
        }
        let store = EmergencyProfileStore(repository: makeRepository())
        await store.load()
        var draft = EmergencyProfileDraft(Self.stored)
        draft.note = "Neu"
        let saved = await store.save(draft)
        #expect(!saved)
        #expect(store.saveError != nil)
        #expect(store.profile == Self.stored)
    }

    @Test("No card where the server has no profile for this person", arguments: [403, 404])
    func unavailable(status: Int) async {
        MockURLProtocol.install { req in Self.answer(req, status: status, "") }
        let store = EmergencyProfileStore(repository: makeRepository())
        await store.load()
        #expect(store.state == .unavailable)
    }

    @Test("Any other failure can be tried again")
    func failed() async {
        MockURLProtocol.install { req in Self.answer(req, status: 422, "") }
        let store = EmergencyProfileStore(repository: makeRepository())
        await store.load()
        #expect(store.state == .failed)
    }

    @Test("The route goes out for the owner and a managed profile's guardian only")
    func route() {
        #expect(APIClient.recordRoute(for: EmergencyProfileRepository.path) == .guardianRecord)
        #expect(APIClient.recordRoute(for: "/api/anamnesis/facts") == .section(.profile))
    }
}
