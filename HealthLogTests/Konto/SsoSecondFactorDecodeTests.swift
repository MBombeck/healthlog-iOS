import Foundation
@testable import HealthLog
import Testing

/// Server 1.51 (#238): `GET /api/auth/me/mfa` gains `ssoSecondFactor`.
/// The app only reads it, so whatever shape arrives, the status read must
/// keep decoding.
@Suite("MfaStatus.ssoSecondFactor")
struct SsoSecondFactorDecodeTests {
    private func decode(_ extra: String) throws -> MfaStatus {
        let json = #"{"totp":{"enabled":true},"recoveryCodesRemaining":8,"webauthn":[],"passkeyNudgeDismissed":false"#
            + extra + "}"
        return try JSONDecoder.hlDefault.decode(MfaStatus.self, from: Data(json.utf8))
    }

    @Test("an older server without the field still decodes")
    func absent() throws {
        let status = try decode("")
        #expect(status.ssoSecondFactor == nil)
        #expect(status.totp.enabled)
    }

    @Test("the field decodes when present")
    func present() throws {
        let status = try decode(#","ssoSecondFactor":{"choosable":true,"askAtSsoSignIn":false}"#)
        #expect(status.ssoSecondFactor == MfaStatus.SsoSecondFactor(choosable: true, askAtSsoSignIn: false))
    }

    @Test("null decodes as absent")
    func null() throws {
        let status = try decode(#","ssoSecondFactor":null"#)
        #expect(status.ssoSecondFactor == nil)
    }

    @Test("a malformed value does not fail the status read")
    func malformed() throws {
        let wrongTypes = try decode(#","ssoSecondFactor":{"choosable":"yes","askAtSsoSignIn":"no"}"#)
        #expect(wrongTypes.ssoSecondFactor == MfaStatus.SsoSecondFactor(choosable: nil, askAtSsoSignIn: nil))
        let notAnObject = try decode(#","ssoSecondFactor":"PROVIDER""#)
        #expect(notAnObject.ssoSecondFactor?.choosable == nil)
        #expect(notAnObject.totp.enabled)
    }
}
