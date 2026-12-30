import Foundation
@testable import HealthLog
import Testing

/// What a tap on a relayed notification may do.
extension PushRelayStoreTests {
    @Test("tap: opening an unopened notification goes Home without a notice; a refused action says so")
    func bodyTapLeavesNoNotice() async {
        let store = makeStore()
        let openedHome = Counter()
        store.openHome = { openedHome.value += 1 }
        await store.apply(sealing(envelope: 1))
        #expect(!store.allowsTap(requestIdentifier: "remote-1", isRemote: true, action: nil))
        #expect(store.refusedAction == nil)
        #expect(openedHome.value == 1)
        #expect(!store.allowsTap(requestIdentifier: "remote-1", isRemote: true))
        #expect(store.refusedAction == .other)
    }

    @Test("tap: swiping an unopened notification away leaves the app where it was")
    func dismissalStaysPut() async {
        let store = makeStore()
        let openedHome = Counter()
        store.openHome = { openedHome.value += 1 }
        await store.apply(sealing(envelope: 1))
        #expect(!store.allowsTap(requestIdentifier: "remote-1", isRemote: true, action: nil, isDismissal: true))
        #expect(openedHome.value == 0)
        #expect(store.refusedAction == nil)
    }

    @Test("tap: a dose that was not entered is not replaced by a lesser refusal")
    func doseKeepsItsNotice() async {
        let store = makeStore()
        await store.apply(sealing(envelope: 1))
        func refuse(_ action: RefusedNotificationAction) {
            #expect(!store.allowsTap(requestIdentifier: "remote-1", isRemote: true, action: action))
        }
        refuse(.other)
        #expect(store.refusedAction == .other)
        refuse(.snooze)
        #expect(store.refusedAction == .snooze)
        refuse(.dose)
        refuse(.other)
        refuse(.snooze)
        #expect(store.refusedAction == .dose)
        // Put away, the next one is reported again.
        store.refusedAction = nil
        refuse(.other)
        #expect(store.refusedAction == .other)
    }

    @Test("question: closing the sheet from Home leaves it open, closing it after a sign-in answers it")
    func closingTheQuestion() {
        let store = makeStore()
        var closed = 0
        PushRelayQuestionSheet.close(.leavesOpen, relay: store) { closed += 1 }
        #expect(!store.cardAnswered)
        PushRelayQuestionSheet.close(.answersNotNow, relay: store) { closed += 1 }
        #expect(store.cardAnswered)
        #expect(closed == 2)
    }

    @Test("tap: the relayed dose confirmation carries what the gate asks for")
    func intakeConfirmationTap() async throws {
        let store = makeStore()
        await store.apply(sealing(envelope: 1))
        let plaintext = RelayPlaintext(
            version: 1,
            type: RelayTemplate.intakeRecorded,
            id: RelayTestSealer.ulid(7),
            issuedAt: 1,
            expiresAt: 2,
            json: .object(["d": .object([
                "medicationId": .string("med-1"),
                "slotInstant": .string("2026-11-21T07:00:00.000Z"),
                "outcome": .string("taken")
            ])])
        )
        ledger.record(RelayNotificationRebuilder.ledgerEntry(
            for: plaintext, requestId: "remote-7", pushClass: .alert, now: now
        ))
        let payload = try #require(RelayIntakeBridge.payload(from: plaintext))
        #expect(store.allowsTap(requestIdentifier: "remote-7", isRemote: true, userInfo: payload))
        #expect(store.refusedAction == nil)
    }
}
