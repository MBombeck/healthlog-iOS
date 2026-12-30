// swiftlint:disable force_unwrapping

// App-target symbols (`ServerLink`, `OnboardingDraftStore`); the SPM test
// build skips the file.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// #314: a pasted or scanned link becomes a server address and, from an
    /// invite link, a token.
    @Suite("Server link from paste or QR (#314)")
    struct ServerLinkTests {
        static let token = "hlv_" + String(repeating: "a1", count: 32)

        @Test("Every page of a server gives its origin", arguments: [
            ("https://health.example.com", "https://health.example.com"),
            ("https://health.example.com/", "https://health.example.com"),
            ("https://Health.Example.com/dashboard?tab=1#top", "https://health.example.com"),
            ("https://health.example.com:8443/auth/login", "https://health.example.com:8443"),
            ("https://health.example.com:443/", "https://health.example.com"),
            ("HTTPS://HEALTH.EXAMPLE.COM/", "https://health.example.com"),
            ("health.example.com", "https://health.example.com"),
            ("  https://health.example.com\n", "https://health.example.com"),
            ("Hier ist mein Server: https://health.example.com/ bis gleich", "https://health.example.com")
        ])
        func origin(raw: String, address: String) throws {
            let link = try ServerLink(parsing: raw)
            #expect(link.address == address)
            #expect(link.inviteToken == nil)
        }

        @Test("Both invite shapes the web hands out carry the token", arguments: [
            "https://health.example.com/auth/register?invite=\(token)",
            "https://health.example.com/invite/\(token)",
            "https://health.example.com/invite?token=\(token)"
        ])
        func invite(raw: String) throws {
            let link = try ServerLink(parsing: raw)
            #expect(link.address == "https://health.example.com")
            #expect(link.inviteToken == Self.token)
        }

        @Test("A damaged token or another page leaves only the address", arguments: [
            "https://health.example.com/auth/register?invite=hlv_123",
            "https://health.example.com/auth/login?invite=\(token)"
        ])
        func damagedInvite(raw: String) throws {
            #expect(try ServerLink(parsing: raw) == ServerLink(address: "https://health.example.com"))
        }

        @Test("Anything that is not https is turned away", arguments: [
            "http://health.example.com", "ftp://health.example.com", "healthlog://invite?token=\(token)"
        ])
        func insecure(raw: String) {
            #expect(throws: AppEnvironment.URLValidationError.insecureScheme) { try ServerLink(parsing: raw) }
        }

        @Test("Text that names no server is turned away", arguments: [
            "", "   \n", "just some words", "mailto:someone@example.com",
            "https://user:pass@health.example.com", "WIFI:T:WPA;S:Home;P:secret;;"
        ])
        func noServer(raw: String) {
            #expect(throws: AppEnvironment.URLValidationError.self) { try ServerLink(parsing: raw) }
        }

        @Test("The token belongs to the server it came with")
        func tokenStaysWithItsServer() throws {
            let link = try ServerLink(parsing: "https://health.example.com/invite/\(Self.token)")
            let same = try #require(URL(string: "https://HEALTH.example.com/"))
            let other = try #require(URL(string: "https://other.example.com"))
            let otherPort = try #require(URL(string: "https://health.example.com:8443"))
            #expect(link.inviteToken(forConfirmed: same) == Self.token)
            #expect(link.inviteToken(forConfirmed: other) == nil)
            #expect(link.inviteToken(forConfirmed: otherPort) == nil)
        }
    }

    @MainActor
    @Suite("Linked invite in the setup draft (#314)")
    struct LinkedInviteDraftTests {
        private let home = URL(string: "https://health.example.com")!
        private let other = URL(string: "https://other.example.com")!

        @Test("Confirming the linked server hands the invite to the sign-in step")
        func confirmed() {
            let draft = OnboardingDraftStore()
            draft.server.link = ServerLink(address: "https://health.example.com", inviteToken: "t")
            #expect(draft.inviteToken == nil, "nothing is applied before the confirmation")
            draft.applyLinkedInvite(confirmed: home)
            #expect(draft.inviteToken == "t")
        }

        @Test("Going back to another server drops it")
        func switchedServer() {
            let draft = OnboardingDraftStore()
            draft.server.link = ServerLink(address: "https://health.example.com", inviteToken: "t")
            draft.applyLinkedInvite(confirmed: home)
            draft.applyLinkedInvite(confirmed: other)
            #expect(draft.inviteToken == nil)

            draft.applyLinkedInvite(confirmed: home)
            draft.server.link = ServerLink(address: "https://other.example.com")
            draft.applyLinkedInvite(confirmed: other)
            #expect(draft.inviteToken == nil, "a plain link after an invite link")
        }

        @Test("An invite from a deep link survives a pasted address")
        func deepLinkInviteStays() {
            let draft = OnboardingDraftStore()
            draft.inviteToken = "deep"
            draft.server.link = ServerLink(address: "https://health.example.com")
            draft.applyLinkedInvite(confirmed: home)
            #expect(draft.inviteToken == "deep")
        }

        @Test("Starting over forgets the link")
        func reset() {
            let draft = OnboardingDraftStore()
            draft.server.link = ServerLink(address: "https://health.example.com", inviteToken: "t")
            draft.applyLinkedInvite(confirmed: home)
            draft.resetOnboarding()
            #expect(draft.inviteToken == nil)
            #expect(draft.server.link == nil)
        }
    }

#endif
