import Foundation
@testable import HealthLog
import SwiftData
import Testing

#if canImport(SpeziChat)
    import SpeziChat
#endif

/// Bughunt 6 (M7, M11, N13) cases of the COACH-R suite, kept in an extension
/// so the suite's own body stays within the length rule. Same suite, same
/// fixtures.
extension CoachReasoningTests {
    @Test("M7: an offer under an older answer closes once a newer answer came, and sends no decision")
    func olderProposalLapses() async throws {
        let api = ReasoningStubAPI(lines: Self.tokens("Notiert.") + [Self.memoryNoteFrame, Self.doneFrame])
        let store = Self.makeStore(api: api)
        await store.send("Ich laufe lieber morgens.")
        let older = try #require(store.chat.last?.id)
        #expect(store.live.proposals[older]?.state == .open)

        // The person asks something else first; the server now only takes a
        // decision for this newer answer.
        await store.send("Und sonst?")
        #expect(store.live.proposals[older]?.state == .lapsed)
        let sentBefore = await api.chatBodyData.count

        await store.answerProposal(for: older, accept: true)
        #expect(await api.chatBodyData.count == sentBefore, "no stale decision reaches the server")
        #expect(store.live.proposals[older]?.state == .lapsed)
    }

    @Test("M11: after a restart the next turn continues the same server conversation")
    func conversationIDSurvivesRestart() async throws {
        let defaults = try #require(UserDefaults(suiteName: "m11.\(UUID().uuidString)"))
        let persistence = try CoachChatStore(container: CoachChatStore.makeInMemory())
        let api = ReasoningStubAPI(lines: Self.tokens("Gut.") + [Self.doneFrame])
        func make() -> CoachConversationStore {
            CoachConversationStore(
                service: LocalLLMService(forcedAvailability: .unsupported),
                persistence: persistence,
                serverService: CoachServerService(api: api),
                serverConsentGate: { true },
                userIDProvider: { "user-A" },
                conversationIDDefaults: defaults
            )
        }
        let first = make()
        await first.send("Wie war mein Schlaf?")
        #expect(first.serverConversationID == "c1")

        // A new process: the transcript comes back from disk, and so does the thread.
        let second = make()
        #expect(second.serverConversationID == "c1")
        await second.send("Und letzte Woche?")
        let bodies = await api.chatBodyData.map(Self.json)
        #expect(bodies.last?["conversationId"] as? String == "c1")

        // "New conversation" forgets it again.
        second.reset()
        #expect(defaults.string(forKey: CoachConversationStore.conversationIDKey(partition: "user-A")) == nil)
    }

    @Test("N13: a deleted conversation is dropped after its 404 and the next turn starts fresh")
    func deletedConversationStartsFresh() async throws {
        let defaults = try #require(UserDefaults(suiteName: "n13.\(UUID().uuidString)"))
        defaults.set("gone", forKey: CoachConversationStore.conversationIDKey(partition: "user-A"))
        let persistence = try CoachChatStore(container: CoachChatStore.makeInMemory())
        persistence.insert(CoachChatMessage(userID: "user-A", role: .user, text: "Hallo", createdAt: .now))
        let api = ReasoningStubAPI(
            lines: [],
            failure: HLError.server(status: 404, code: "coach.conversation.notFound", message: "not found")
        )
        let store = CoachConversationStore(
            service: LocalLLMService(forcedAvailability: .unsupported),
            persistence: persistence,
            serverService: CoachServerService(api: api),
            serverConsentGate: { true },
            userIDProvider: { "user-A" },
            conversationIDDefaults: defaults
        )
        #expect(store.serverConversationID == "gone")
        await store.send("Und jetzt?")
        #expect(store.serverConversationID == nil)
        guard case let .serverFailed(error)? = store.lastError else {
            Issue.record("expected a server failure")
            return
        }
        #expect(error as? CoachServerError == .provider("coach.conversation.notFound"))
        await store.send("Noch einmal")
        let bodies = await api.chatBodyData.map(Self.json)
        #expect(bodies.last?["conversationId"] == nil, "the next turn starts a new conversation")
    }

    @Test("N13: a message over 4000 characters is refused before it is sent, with its own reason")
    func overlongMessageIsNamed() async {
        let api = ReasoningStubAPI(lines: Self.tokens("Gut.") + [Self.doneFrame])
        let store = Self.makeStore(api: api)
        await store.send(String(repeating: "a", count: 4001))
        #expect(await api.chatBodyData.isEmpty)
        guard case let .serverFailed(error)? = store.lastError else {
            Issue.record("expected a server failure")
            return
        }
        #expect(error as? CoachServerError == .provider("coach.message.tooLong"))
    }
}
