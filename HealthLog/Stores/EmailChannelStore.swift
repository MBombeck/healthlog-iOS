import Foundation
import Observation

/// The email channel on Settings › Notifications: the address, the switch
/// and the test mail (``EmailChannelRepository``).
///
/// **The gate is the server's.** The card is offered only while the last
/// read says the operator configured SMTP (`smtpConfigured`). Before the
/// first answer, after a failed read and on an instance without SMTP there
/// is no way in. A save or a test the server refuses with 400 reads the
/// channel again, so a card whose SMTP went away while it stood open goes
/// away too.
///
/// A user-config write, not health data: a failed write shows its error and
/// the person tries again; nothing is queued.
@MainActor
@Observable
public final class EmailChannelStore {
    public private(set) var config: EmailChannelConfig?
    public private(set) var isWorking = false
    public private(set) var error: HLError?
    /// `true` after the mail server accepted a test; cleared by the next
    /// action.
    public private(set) var testSucceeded = false
    /// Why the last test failed, when the server named it.
    public private(set) var testFailure: NotificationChannelTestFailure?

    private let repo: EmailChannelRepository

    public init(repo: EmailChannelRepository) {
        self.repo = repo
    }

    /// Whether the card is offered: an answer that says SMTP is configured.
    public var showsCard: Bool {
        config?.smtpConfigured == true
    }

    public func load() async {
        do {
            config = try await repo.config()
        } catch {
            // A read that failed leaves what was read before; without any
            // answer there is no card.
        }
    }

    /// Saves the address and the switch, then reads the channel again.
    public func save(recipient: String, enabled: Bool) async {
        await run {
            try await self.repo.save(recipient: recipient, enabled: enabled)
            await self.load()
        }
    }

    public func sendTest() async {
        // Needs a real server or provider: in the demo, a short notice.
        guard !DemoNotice.intercept() else { return }
        await run {
            self.testSucceeded = try await self.repo.test().sent
        }
    }

    private func run(_ action: () async throws -> Void) async {
        isWorking = true
        error = nil
        testSucceeded = false
        testFailure = nil
        defer { isWorking = false }
        do {
            try await action()
        } catch let failure as APIRefusalDetail {
            testFailure = NotificationChannelTestFailure(failure)
        } catch let refused as HLError {
            error = refused
            // 400 is the instance's refusal (no SMTP, or nothing saved to
            // test): the channel as the server holds it decides the card.
            if case .server(400, _, _) = refused { await load() }
        } catch {
            self.error = .unknown(String(describing: error))
        }
    }
}
