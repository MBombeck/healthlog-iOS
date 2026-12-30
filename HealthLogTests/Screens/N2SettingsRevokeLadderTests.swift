import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// The red actions in Settings that end access without deleting an entry
/// ride the delete ladder: they ask first, cannot be swiped through, answer
/// with their own word instead of "Delete", and run the revoke exactly once.
@MainActor
@Suite("Settings revoke on the delete ladder")
struct N2SettingsRevokeLadderTests {
    @MainActor
    private final class Log {
        var revokes = 0
    }

    private struct Case {
        let name: String
        let make: (@escaping @MainActor () async -> Void) -> HLDeleteAction
        let title: LocalizedStringKey
        let message: LocalizedStringKey
        let word: LocalizedStringKey
    }

    private static let cases: [Case] = [
        Case(
            name: "session",
            make: { SettingsRevokeAction.session(perform: $0) },
            title: "sessions.revoke.confirmTitle",
            message: "sessions.revoke.confirmBody",
            word: "sessions.revoke.confirmAction"
        ),
        Case(
            name: "connection",
            make: { SettingsRevokeAction.connection(perform: $0) },
            title: "Disconnect this assistant?",
            message: "It loses access to your health record immediately, including any refresh it holds. You can connect it again later.",
            word: "Disconnect"
        ),
        Case(
            name: "token",
            make: { SettingsRevokeAction.token(perform: $0) },
            title: "Revoke this token?",
            message: "Anything using this token stops working immediately. This can't be undone.",
            word: "Revoke token"
        ),
        Case(
            name: "share link",
            make: { SettingsRevokeAction.shareLink(perform: $0) },
            title: "Revoke this share link?",
            message: "The doctor will lose access immediately. This can't be undone.",
            word: "Revoke link"
        )
    ]

    /// A passkey is an entry and says "Delete"; it asks and runs like the
    /// others.
    private static let passkey = Case(
        name: "passkey",
        make: { SettingsRevokeAction.passkey(perform: $0) },
        title: "settings.passkeys.delete.title",
        message: "settings.passkeys.delete.message",
        word: HLControlWord.delete.key
    )

    @Test("every revoke asks first and cannot be swiped through")
    func asksFirst() {
        for item in Self.cases + [Self.passkey] {
            let action = item.make {}
            #expect(action.requiresConfirmation, "\(item.name)")
            #expect(!action.allowsFullSwipe, "\(item.name)")
        }
    }

    @Test("every revoke keeps the question and answers with its own word, never Delete")
    func ownWord() {
        for item in Self.cases {
            let action = item.make {}
            #expect(action.question?.title == Text(item.title), "\(item.name)")
            #expect(action.question?.message == Text(item.message), "\(item.name)")
            #expect(action.word == item.word, "\(item.name)")
            #expect(action.word != HLControlWord.delete.key, "\(item.name)")
            #expect(action.symbol == SettingsRevokeAction.symbol, "\(item.name)")
            #expect(action.symbol != HLDeleteAction.deleteSymbol, "\(item.name)")
        }
    }

    @Test("the answer to the question revokes exactly once")
    func revokesOnce() async {
        for item in Self.cases + [Self.passkey] {
            let log = Log()
            let runner = HLDeleteRunner()
            let action = item.make { log.revokes += 1 }
            runner.trigger(action)
            #expect(runner.isAsking, "\(item.name)")
            #expect(log.revokes == 0, "\(item.name): nothing runs before the answer")
            runner.confirm()
            for _ in 0 ..< 1000 where log.revokes == 0 || runner.isRunning {
                await Task.yield()
            }
            #expect(log.revokes == 1, "\(item.name)")
        }
    }

    @Test("a passkey keeps its question and its word")
    func passkeyWords() {
        let action = Self.passkey.make {}
        #expect(action.question?.title == Text(Self.passkey.title))
        #expect(action.question?.message == Text(Self.passkey.message))
        #expect(action.word == Self.passkey.word)
    }

    @Test("a share link says whether it was opened, also when it was not")
    func shareLinkOpened() {
        #expect(ShareLinkRow.openedText(count: 0) == String(localized: "shareLink.row.neverOpened"))
        #expect(ShareLinkRow.openedText(count: 0) != "shareLink.row.neverOpened")
        #expect(ShareLinkRow.openedText(count: 3).contains("3"))
    }

    @Test("the access-header error line keeps its identifier in Settings and onboarding")
    func accessHeaderErrorIdentifier() {
        #expect(ServerAccessHeadersEditor.errorIdentifier == "serverAccessHeaders.error")
    }
}
