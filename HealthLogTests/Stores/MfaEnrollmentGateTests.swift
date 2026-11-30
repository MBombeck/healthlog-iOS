// The forced second-factor enrolment gate.
//
// Two contracts are pinned here, both fail-safety properties rather than
// features:
//
//  1. `shouldGate` must stay DOWN until the requirement actually resolved. A
//     gate that raises on an unresolved read would lock a user out of a healthy
//     account on a network blip — strictly worse than the bug it fixes.
//  2. The cookie predicate must require an exact `required` value. The server
//     clears the hint by emitting an empty/expired cookie, so a lenient
//     "cookie present ⇒ gate" reading would leave the user permanently gated
//     after they enrolled — a trap with no exit but sign-out.

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    @Suite("Forced-MFA enrolment gate (parity 2.3)")
    struct MfaEnrollmentGateTests {
        private func cookie(name: String, value: String) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [
                .name: name,
                .value: value,
                .domain: "test.healthlog.local",
                .path: "/"
            ]))
        }

        // MARK: - shouldGate

        @Test("A server refusal of this session raises the gate")
        func gatesWhenResolvedAndEnforced() {
            #expect(MfaEnrollmentGateStore.shouldGate(hasLoaded: true, isEnforcedByServer: true))
        }

        @Test("No refusal leaves the shell mounted")
        func noGateWithoutRefusal() {
            #expect(!MfaEnrollmentGateStore.shouldGate(hasLoaded: true, isEnforcedByServer: false))
        }

        @Test("An unresolved read never gates, so a network blip cannot lock the user out")
        func neverGatesBeforeResolve() {
            // Load-bearing: the state is meaningless until `hasLoaded`, and a
            // transient error deliberately leaves `hasLoaded` false.
            #expect(!MfaEnrollmentGateStore.shouldGate(hasLoaded: false, isEnforcedByServer: true))
            #expect(!MfaEnrollmentGateStore.shouldGate(hasLoaded: false, isEnforcedByServer: false))
        }

        @Test("Server 1.50: required without a refusal is a notice, never the gate")
        func requiredWithoutRefusalIsANotice() {
            #expect(MfaEnrollmentGateStore.showsRequiredNotice(hasLoaded: true, isRequired: true, isEnforcedByServer: false))
            #expect(!MfaEnrollmentGateStore.showsRequiredNotice(hasLoaded: true, isRequired: true, isEnforcedByServer: true))
            #expect(!MfaEnrollmentGateStore.showsRequiredNotice(hasLoaded: false, isRequired: true, isEnforcedByServer: false))
            #expect(!MfaEnrollmentGateStore.showsRequiredNotice(hasLoaded: true, isRequired: false, isEnforcedByServer: false))
        }

        // MARK: - Cookie predicate

        @Test("The server's pending hint cookie is recognised")
        func detectsPendingCookie() throws {
            let jar = try [cookie(name: "hl_mfa_enroll", value: "required")]
            #expect(MfaEnrollmentRepository.isEnrollmentPending(cookies: jar))
        }

        @Test("An empty cookie jar reads as not-required")
        func emptyJarIsNotPending() {
            #expect(!MfaEnrollmentRepository.isEnrollmentPending(cookies: []))
        }

        @Test("A cleared hint cookie must not keep gating the user after they enrolled")
        func clearedCookieIsNotPending() throws {
            // The server clears the hint by emitting the cookie with an empty
            // value. Reading "name present" as pending would trap the user.
            let jar = try [cookie(name: "hl_mfa_enroll", value: "")]
            #expect(!MfaEnrollmentRepository.isEnrollmentPending(cookies: jar))
        }

        @Test("An unrelated cookie never raises the gate")
        func unrelatedCookieIsNotPending() throws {
            let jar = try [cookie(name: "hl_session", value: "required")]
            #expect(!MfaEnrollmentRepository.isEnrollmentPending(cookies: jar))
        }

        // MARK: - /me projection

        @Test("A server that omits the field decodes to nil so the cookie fallback governs")
        func absentFieldDecodesNil() throws {
            let decoded = try JSONDecoder.hlDefault.decode(
                AuthMeMfaEnrollment.self, from: Data("{}".utf8)
            )
            #expect(decoded.mfaEnrollmentRequired == nil)
        }

        @Test("A server that publishes the field decodes it as authoritative")
        func presentFieldDecodes() throws {
            let decoded = try JSONDecoder.hlDefault.decode(
                AuthMeMfaEnrollment.self,
                from: Data(#"{"mfaEnrollmentRequired": true}"#.utf8)
            )
            #expect(decoded.mfaEnrollmentRequired == true)
        }
    }

#endif
