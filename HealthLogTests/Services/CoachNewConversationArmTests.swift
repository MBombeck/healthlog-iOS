// swiftlint:disable force_unwrapping
import Foundation
@testable import HealthLog
import Testing

/// **WO-171 — "New conversation" keeps the chosen assistant.**
///
/// `reset()` used to clear `usingServerFallback` / `usingBYO` without deriving
/// the arm again, so the empty conversation after "Coach options > New
/// conversation" claimed "Answered privately on your iPhone. Your data never
/// leaves the device." while External AI or an own key was answering. The reset
/// now seeds the arm from the current pick (as opening the sheet does), and the
/// welcome's on-device note needs `OnDeviceHealthText.isEnabled`, which is off
/// in 1.7.1.
@MainActor
@Suite("Coach new conversation — arm follows the pick")
struct CoachNewConversationArmTests {
    @Test("External AI: after New conversation the server arm stays and no on-device note shows")
    func newConversationKeepsServerArm() {
        // A capable device on purpose: even then nothing may claim the
        // on-device path while the switch is off.
        let store = CoachConversationStore(
            service: LocalLLMService(forcedAvailability: .available),
            serverService: CoachServerService(api: StubNewConversationAPIClient()),
            serverConsentGate: { true }
        )
        store.prefersServerArm = { true }
        store.seedIntendedArm()
        #expect(store.usingServerFallback)

        store.reset()

        #expect(store.shouldUseServerFallback)
        #expect(store.usingServerFallback == true)
        #expect(store.usingBYO == false)
        #expect(store.showsOnDevicePrivacyNote == false)
    }

    @Test("Own key: after New conversation the BYO arm stays and no on-device note shows")
    func newConversationKeepsBYOArm() {
        let store = CoachConversationStore(service: LocalLLMService(forcedAvailability: .available))
        store.byoService = BYOLLMService(
            keyStore: BYOKeyStore(keychain: InMemoryKeychain()),
            session: URLSession(configuration: .ephemeral),
            consentGate: { _ in true }
        )
        store.byoProviderResolver = { .openAI }
        store.seedIntendedArm()
        #expect(store.usingBYO)

        store.reset()

        #expect(store.shouldUseBYO)
        #expect(store.usingBYO == true)
        #expect(store.usingServerFallback == false)
        #expect(store.showsOnDevicePrivacyNote == false)
    }

    @Test("No assistant: the on-device note stays off on a capable device")
    func onDeviceNoteNeedsTheSwitch() {
        let store = CoachConversationStore(service: LocalLLMService(forcedAvailability: .available))
        store.reset()
        #expect(store.usingServerFallback == false)
        #expect(store.usingBYO == false)
        #expect(store.showsOnDevicePrivacyNote == false)
    }
}

/// Minimal `APIClientProtocol` stub; these tests never send a turn.
private actor StubNewConversationAPIClient: APIClientProtocol {
    func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
        throw HLError.unknown("send not stubbed")
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {
        throw HLError.unknown("sendVoid not stubbed")
    }

    func download(_ request: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: URL(string: "https://example.test\(request.path)")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        return (Data(), response)
    }
}
