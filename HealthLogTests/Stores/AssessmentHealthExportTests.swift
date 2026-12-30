import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif
@testable import HealthLog
import Synchronization
import Testing

// swiftlint:disable force_unwrapping

/// A completed PHQ-9 or GAD-7 goes to Apple Health once, only after the
/// person allowed it, and never changes the check-in itself (#323).
@MainActor
@Suite("PHQ-9 and GAD-7 to Apple Health", .serialized, .mockURLSession)
struct AssessmentHealthExportTests {
    private final class Writer: AssessmentHealthWriting {
        struct State {
            var allowed: Bool
            var asked = 0
            var saved: [AssessmentHealthCopy] = []
            var failsToSave = false
        }

        let state: Mutex<State>

        init(allowed: Bool) {
            state = Mutex(State(allowed: allowed))
        }

        func requestAuthorization() async throws {
            state.withLock { $0.asked += 1 }
        }

        func isAllowed() async -> Bool {
            state.withLock { $0.allowed }
        }

        func save(_ copy: AssessmentHealthCopy) async throws {
            try state.withLock { state in
                if state.failsToSave { throw HLError.unknown("refused") }
                state.saved.append(copy)
            }
        }
    }

    private struct World {
        let store: MentalHealthStore
        let export: AssessmentHealthExport
        let writer: Writer
        let keychain: InMemoryKeychain
        let defaults: UserDefaults
    }

    private func world(allowed: Bool = true, ownRecord: Bool = true) throws -> World {
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try keychain.setString("token", forKey: KeychainKey.authToken)
        try keychain.setString("usr_a", forKey: KeychainKey.userID)
        // Sign-in stores the server with the session; the answer is kept per server.
        try keychain.setString(
            #require(CredentialHostBinding.fingerprint(of: environment.baseURL)),
            forKey: KeychainKey.credentialHostFingerprint
        )
        let api = APIClient(environment: environment, keychain: keychain, sessionConfiguration: .mock())
        let repository = try MentalHealthRepository(api: api, outbox: OutboxQueue(inMemory: true))
        let store = MentalHealthStore(repository: repository, presentedLocale: "en")
        let defaults = try #require(UserDefaults(suiteName: "AssessmentHealthExportTests.\(UUID().uuidString)"))
        let writer = Writer(allowed: allowed)
        let export = AssessmentHealthExport(
            writer: writer, keychain: keychain, defaults: defaults, isOwnRecord: { ownRecord }
        )
        store.appleHealth = export
        return World(store: store, export: export, writer: writer, keychain: keychain, defaults: defaults)
    }

    private func answer(_ instrument: MentalHealthInstrument = .gad7, status: Int = 201) {
        MockURLProtocol.install { req in
            let isPost = req.httpMethod == "POST"
            let body = isPost ? """
            {"data":{"assessment":{"id":"mh1","instrument":"\(instrument.rawValue)","locale":"en","version":"standard",
              "totalScore":7,"severityBand":"mild","item9Flagged":false,"crisisShownAt":null,
              "takenAt":"2026-06-28T08:00:00.000Z","createdAt":"2026-06-28T08:00:00.000Z"},
             "actionThreshold":10,"crisis":null},"error":null}
            """ : #"{"data":{"assessments":[],"trends":[]},"error":null}"#
            let code = isPost ? status : 200
            return (HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    private func complete(_ store: MentalHealthStore, _ instrument: MentalHealthInstrument = .gad7) async {
        store.begin(instrument)
        for index in 0 ..< instrument.itemCount {
            store.setAnswer(1, at: index)
        }
        await store.submit()
    }

    @Test("nothing is written or asked before a yes; the yes covers the check-in on screen, and the next goes by itself")
    func asksOnceThenWrites() async throws {
        answer()
        let w = try world()
        await complete(w.store)
        #expect(w.store.phase == .result)
        #expect(w.export.offersCard)
        #expect(w.writer.state.withLock { $0.asked == 0 && $0.saved.isEmpty })

        await w.export.allow()
        #expect(w.export.isEnabled)
        #expect(!w.export.offersCard)
        let saved = w.writer.state.withLock { $0.saved }
        #expect(saved.map(\.recordID) == ["mh1"])
        #expect(saved.first?.items == Array(repeating: 1, count: 7))
        #expect(saved.first?.takenAt == MentalHealthDateFormat.date("2026-06-28T08:00:00.000Z"))

        await complete(w.store)
        #expect(!w.export.offersCard)
        #expect(w.writer.state.withLock { $0.saved.count } == 2)
        #expect(w.writer.state.withLock { $0.asked } == 1)
    }

    @Test("a refusal in the sheet, or the cross: off, not asked again, the check-in is untouched")
    func refusalChangesNothing() async throws {
        answer()
        let refused = try world(allowed: false)
        await complete(refused.store)
        await refused.export.allow()
        #expect(!refused.export.isEnabled)
        #expect(refused.export.wasRefused)
        #expect(refused.writer.state.withLock { $0.saved.isEmpty })
        #expect(refused.store.phase == .result)
        #expect(refused.store.lastError == nil)

        let declined = try world()
        await complete(declined.store)
        declined.export.decline()
        await complete(declined.store)
        #expect(!declined.export.offersCard)
        #expect(declined.writer.state.withLock { $0.asked == 0 && $0.saved.isEmpty })

        // The switch stays the way back.
        await declined.export.setEnabled(true)
        #expect(declined.export.isEnabled)
    }

    @Test("a save Apple Health refuses leaves the result as it is")
    func failedSaveIsQuiet() async throws {
        answer()
        let w = try world()
        await w.export.setEnabled(true)
        w.writer.state.withLock { $0.failsToSave = true }
        await complete(w.store)
        #expect(w.store.phase == .result)
        #expect(w.store.result?.serverDerived == true)
        #expect(w.store.lastError == nil)
    }

    @Test("closing the result drops the answers, so a later yes writes nothing old")
    func closingReleasesAnswers() async throws {
        answer()
        let w = try world()
        await complete(w.store)
        w.store.backToChoose()
        #expect(!w.export.offersCard)
        await w.export.allow()
        #expect(w.writer.state.withLock { $0.saved.isEmpty })
    }

    @Test("a check-in that waits to be sent is written under its own id")
    func queuedCheckIn() async throws {
        answer(status: 503)
        let w = try world()
        await w.export.setEnabled(true)
        await complete(w.store)
        #expect(w.store.result?.serverDerived == false)
        let saved = w.writer.state.withLock { $0.saved }
        #expect(saved.count == 1)
        #expect(saved.first?.recordID == saved.first?.externalID)
    }

    @Test("someone else's record never reaches this phone's Apple Health")
    func otherRecord() async throws {
        answer()
        let w = try world(ownRecord: false)
        await complete(w.store)
        #expect(!w.export.offersCard)
        await w.export.setEnabled(true)
        #expect(!w.export.isEnabled)
        #expect(w.writer.state.withLock { $0.asked == 0 && $0.saved.isEmpty })
    }

    @Test("the answer belongs to one account and goes with its deletion")
    func perAccount() async throws {
        let w = try world()
        await w.export.setEnabled(true)
        w.export.clearOnLogout()
        try w.keychain.setString("usr_b", forKey: KeychainKey.userID)
        w.export.reloadChoice()
        #expect(w.export.choice == nil)

        try w.keychain.setString("usr_a", forKey: KeychainKey.userID)
        w.export.reloadChoice()
        #expect(w.export.isEnabled)
        w.export.forgetChoice()
        w.export.reloadChoice()
        #expect(w.export.choice == nil)
    }

    @Test("only a complete PHQ-9 or GAD-7 has a copy")
    func copyRules() {
        func copy(_ instrument: MentalHealthInstrument, _ items: [Int]) -> AssessmentHealthCopy? {
            AssessmentHealthCopy(instrument: instrument, items: items, externalID: "e", assessment: nil)
        }
        #expect(copy(.phq9, Array(repeating: 0, count: 9)) != nil)
        #expect(copy(.gad7, Array(repeating: 3, count: 7)) != nil)
        #expect(copy(.gad7, Array(repeating: 4, count: 7)) == nil)
        #expect(copy(.phq9, Array(repeating: 0, count: 8)) == nil)
        #expect(copy(.who5, Array(repeating: 1, count: 5)) == nil)
        #expect(copy(.sci, Array(repeating: 1, count: 8)) == nil)
    }

    #if canImport(HealthKit)
        @Test("the sample carries answers, score, ids and marker, and the ingest skips it")
        func sample() throws {
            let items = [1, 2, 3, 0, 1, 0, 0, 1, 0]
            let copy = try #require(AssessmentHealthCopy(
                instrument: .phq9, items: items, externalID: "client-1", assessment: nil
            ))
            let sample = try #require(AssessmentHealthWriter.sample(for: copy) as? HKPHQ9Assessment)
            #expect(sample.answers.map(\.rawValue) == items)
            #expect(sample.score == items.reduce(0, +))
            #expect(sample.metadata?[HKMetadataKeyExternalUUID] as? String == "client-1")
            let syncIdentifier = sample.metadata?[HKMetadataKeySyncIdentifier]
            #expect(syncIdentifier as? String == "dev.healthlog.assessment/client-1")
            #expect(HealthKitCopySyncIdentity.serverID(fromSyncIdentifier: syncIdentifier) == nil)
            #expect(AppleHealthIngestHKTypes.measurementEntry(from: sample) == nil)
        }

        @Test("the first sheet does not ask to write check-ins")
        func notInTheFirstSheet() {
            let share = Set(HealthKitService.defaultWriteTypes.map(\.identifier))
                .union(HealthKitFirstSheet.extraWriteTypes(includingCycle: true).map(\.identifier))
            #expect(share.isDisjoint(with: AppleHealthIngestTypes.assessmentIdentifiers))
        }
    #endif
}

// swiftlint:enable force_unwrapping
