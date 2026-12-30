import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The side-effect log with the server's own list of entries (#302,
/// `medication.side-effect-taxonomy`): what the picker offers, and that an
/// entry the app does not know keeps its name on every way.
@Suite("Side effects, contract 1.51")
struct SideEffectTaxonomyContractTests {
    private static let key = ServerFeatureKeys.joined(["medication.side-effect-taxonomy"])

    private static func list(_ name: String = "") throws -> MedicationSideEffectListDTO {
        try Contract151.answer("sideeffects/get-side-effects\(name)")
    }

    @Test("the list brings the entries to offer and each row its name")
    func decodes() throws {
        let list = try Self.list()
        #expect(list.items.map(\.entryLabel) == ["Other", "Nausea"])
        #expect(list.items.allSatisfy { $0.notesUnreadable == false })
        let taxonomy = try #require(list.taxonomy)
        #expect(taxonomy.groups.map(\.label) == [nil])
        #expect(taxonomy.entries.map(\.entry) == [
            "NAUSEA", "VOMITING", "DIARRHEA", "CONSTIPATION", "ABDOMINAL_PAIN",
            "DIZZINESS", "LOW_ENERGY", "HEADACHE", "SKIN_REACTION", "OTHER"
        ])
        #expect(taxonomy.noteMaxLength == 280)
    }

    @Test("an injection adds its site, a GLP-1 medication keeps its 22 entries and gets the general ones last")
    func otherLists() throws {
        let injection = try #require(Self.list("-injection-de").taxonomy)
        #expect(injection.groups.map(\.key) == ["COMMON", "INJECTION_SITE"])
        #expect(injection.groups.map(\.label) == [nil, "Injektionsstelle"])
        let glp1 = try SideEffectChoices(#require(Self.list("-glp1").taxonomy))
        #expect(glp1.groups.map(\.key) == ["GI", "METABOLIC", "INJECTION_SITE", "COGNITIVE", "GLP1_SPECIFIC", "GENERAL"])
        #expect(glp1.groups.last?.entries.map(\.entry) == ["SKIN_REACTION", "OTHER"])
        let old = Set(glp1.groups.dropLast().flatMap(\.entries).map(\.entry))
        #expect(old == SideEffectTaxonomy.entriesBeforeTaxonomy)
    }

    @Test("what an older server refuses waits for the feature, everything else goes out as before")
    func gatedEntries() throws {
        #expect(SideEffectTaxonomy.entriesBeforeTaxonomy == Set(SideEffectKind.pickerCases(headacheOffered: true).map(\.rawValue)))
        func feature(_ entry: String) throws -> ServerFeatureKey? {
            let body = MedicationSideEffectCreate(entry: entry, severity: 2, occurredAt: nil, notes: nil)
            let payload = OutboxQueue.Payloads.CreateMedicationSideEffect(medicationId: "m", body: body)
            return try OutboxQueue.Operation(kind: .createMedicationSideEffect, payload: JSONEncoder.hlDefault.encode(payload))
                .requiredFeature
        }
        #expect(try feature("NAUSEA") == nil)
        #expect(try feature("SKIN_REACTION") == .sideEffectTaxonomy)
        #expect(try feature("OTHER") == .sideEffectTaxonomy)
        #expect(try feature("HAIR_LOSS") == .sideEffectTaxonomy)
    }

    @Test("a list without it, or with one this build cannot read, stays whole")
    func tolerant() throws {
        for extra in ["", #","taxonomy":null"#, #","taxonomy":{"groups":"later"}"#, #","taxonomy":{"groups":[],"noteMaxLength":280}"#] {
            let json = #"{"items":[],"meta":{"total":0}\#(extra)}"#
            #expect(try JSONDecoder.hlDefault.decode(MedicationSideEffectListDTO.self, from: Data(json.utf8)).taxonomy == nil)
        }
    }

    @Test("with the key the picker is the server's list; without it nothing new is offered")
    func choices() throws {
        let taxonomy = try Self.list().taxonomy
        let offered = SideEffectChoices.offered(taxonomy, builtIn: [.cognitive], featureKeys: Self.key)
        #expect(offered.groups == taxonomy?.groups)
        #expect(offered.first == "NAUSEA")
        for older in [
            SideEffectChoices.offered(taxonomy, builtIn: SideEffectKind.Category.allCases, featureKeys: nil),
            SideEffectChoices.offered(nil, builtIn: SideEffectKind.Category.allCases, featureKeys: Self.key)
        ] {
            let entries = older.groups.flatMap(\.entries).map(\.entry)
            #expect(entries.count == 21)
            #expect(!entries.contains("SKIN_REACTION"))
            #expect(!entries.contains("OTHER"))
        }
    }

    @Test("an entry that needs a note cannot be saved without one")
    func noteRequired() throws {
        let choices = try SideEffectChoices(#require(Self.list().taxonomy))
        #expect(!choices.canSave("OTHER", note: ""))
        #expect(choices.canSave("OTHER", note: "Dry mouth"))
        #expect(choices.canSave("NAUSEA", note: ""))
        let refusal = try Contract151.refusal("sideeffects/post-side-effects-note-missing", status: 422)
        #expect(refusal.userFacingDescription == String(localized: "glp1.sideEffect.error.noteRequired"))
    }

    @Test("a new entry goes out with the server's own fields, and its answer and the delete's read")
    func create() throws {
        let example = try JSONDecoder.hlDefault.decode(
            MedicationSideEffectCreate.self, from: Contract151.body("sideeffects/post-side-effects.request.json")
        )
        let at = try #require(ISO8601DateFormatter().date(from: "2026-12-23T20:15:00+01:00"))
        #expect(example == MedicationSideEffectCreate(entry: "SKIN_REACTION", severity: 3, occurredAt: at, notes: "Left forearm"))
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(example)) as? [String: Any]
        #expect(sent?.keys.sorted() == ["entry", "notes", "occurredAt", "severity"])
        let row: MedicationSideEffectDTO = try Contract151.answer("sideeffects/post-side-effects")
        #expect(row.id == "cm4se003")
        #expect(row.entryLabel == "Skin reaction")
        let gone: MedicationMutationAck = try Contract151.answer("sideeffects/delete-side-effects-logid")
        #expect(gone.deleted)
    }

    @Test("a note is counted in UTF-16 units and cut between two characters")
    func noteLength() {
        #expect(String(repeating: "a", count: 300).limited(toUTF16: 280).count == 280)
        #expect("kurz".limited(toUTF16: 280) == "kurz")
        let flags = String(repeating: "🇩🇪", count: 100).limited(toUTF16: 280)
        #expect(flags.utf16.count == 280)
        #expect(flags.count == 70)
    }
}

/// The store around that list, against the mocked server.
@Suite("Side effects in the store, contract 1.51", .serialized, .mockURLSession)
@MainActor
struct SideEffectTaxonomyStoreTests {
    private static func makeServer(swr: SWRCoordinator? = nil) throws -> MedicationTherapyLogRepository {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.9.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return try MedicationTherapyLogRepository(api: api, outbox: OutboxQueue(inMemory: true), swr: swr)
    }

    private static func makeStore(_ server: MedicationTherapyLogRepository) throws -> SideEffectsLogbookStore {
        let local = try GLP1LocalRepository(store: GLP1LocalStore(modelContainer: GLP1LocalStore.makeInMemory()))
        return SideEffectsLogbookStore(medicationID: "cm4med01", repo: local, serverRepo: server)
    }

    /// Answers with `body` under `status`; `nil` is no connection.
    private static func answer(_ status: Int, _ body: Data?) -> Bodies {
        let bodies = Bodies()
        MockURLProtocol.install { request in
            bodies.note(request)
            guard let body else { throw URLError(.notConnectedToInternet) }
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, body)
        }
        return bodies
    }

    private final class Bodies: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [String] = []

        func note(_ request: URLRequest) {
            guard let body = SharingWire.bodyBytes(of: request) else { return }
            lock.withLock { sent.append(Contract151.sent(body)) }
        }

        var all: [String] {
            lock.withLock { sent }
        }
    }

    @Test("an entry this build does not know keeps its name, is sent as it is and never counted together")
    func unknownEntry() async throws {
        let store = try Self.makeStore(Self.makeServer())
        let row = #"{"id":"s1","userId":"u","medicationId":"m","category":"GENERAL","entry":"HAIR_LOSS","entryLabel":"Haarausfall","#
            + #""severity":2,"occurredAt":"\#(ISO8601DateFormatter().string(from: .now))","notes":null,"createdAt":null}"#
        let taxonomy = #"{"groups":[{"key":"COMMON","label":null,"entries":[{"entry":"HAIR_LOSS","label":"Haarausfall","noteRequired":false}]}],"noteMaxLength":280}"#
        _ = Self.answer(200, Data(#"{"data":{"items":[\#(row)],"meta":{"total":1},"taxonomy":\#(taxonomy)},"error":null}"#.utf8))
        await store.load()
        let read = try #require(store.entries.first)
        #expect(read.serverEntry == "HAIR_LOSS")
        #expect(store.label(for: read) == "Haarausfall")
        #expect(store.summaryByKind.isEmpty)

        let sent = Self.answer(201, Data(#"{"data":\#(row.replacingOccurrences(of: "s1", with: "s2")),"error":null}"#.utf8))
        #expect(await store.log(loggedAt: .now, entry: "HAIR_LOSS", severity: 2, note: nil) == nil)
        #expect(sent.all.first?.contains(#""entry":"HAIR_LOSS""#) == true)
        #expect(store.entries.count == 2)
        #expect(store.entries.allSatisfy { store.label(for: $0) == "Haarausfall" })
    }

    @Test("a note the server cannot read keeps its row and says so; the rest of the list stays")
    func unreadableNote() async throws {
        let store = try Self.makeStore(Self.makeServer())
        let row = #"{"id":"s1","userId":"u","medicationId":"m","category":"GENERAL","entry":"OTHER","entryLabel":"Other","#
            + #""severity":2,"occurredAt":"\#(ISO8601DateFormatter().string(from: .now))","notes":null,"notesUnreadable":true,"createdAt":null}"#
        _ = Self.answer(200, Data(#"{"data":{"items":[\#(row)],"meta":{"total":1}},"error":null}"#.utf8))
        await store.load()
        let read = try #require(store.entries.first)
        #expect(read.noteUnreadable)
        #expect(read.note == nil)
    }

    @Test("a note goes out no longer than the server takes")
    func longNote() async throws {
        let store = try Self.makeStore(Self.makeServer())
        let sent = try Self.answer(201, Contract151.body("sideeffects/post-side-effects.response.json"))
        await store.log(loggedAt: .now, entry: "OTHER", severity: 2, note: String(repeating: "x", count: 400))
        #expect(store.entries.first?.note?.count == 280)
        let body = try JSONDecoder.hlDefault.decode(MedicationSideEffectCreate.self, from: Data(#require(sent.all.first).utf8))
        #expect(body.notes?.count == 280)
    }

    @Test("without a connection the last list read stays the picker's list, until the sign-out")
    func remembered() async throws {
        let swr = try SWRCoordinator(cache: SWRCache(modelContainer: SWRCache.makeInMemory()), reachability: OfflineReachability())
        let server = try Self.makeServer(swr: swr)
        _ = try Self.answer(200, Contract151.body("sideeffects/get-side-effects.response.json"))
        let first = try Self.makeStore(server)
        await first.load()
        #expect(first.taxonomy != nil)
        await swr.drainPendingWrites()

        _ = Self.answer(0, nil)
        let second = try Self.makeStore(server)
        await second.load()
        #expect(second.taxonomy == first.taxonomy)

        await swr.invalidateAll()
        #expect(await server.rememberedTaxonomy(medicationID: "cm4med01") == nil)
    }
}
