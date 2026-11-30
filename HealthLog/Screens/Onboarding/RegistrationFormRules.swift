import SwiftUI

/// The client-side checks of the registration sheet, held to the server's
/// `registerSchema` (`src/lib/validations/auth.ts`). The server stays the
/// judge; these keep a request the server would refuse from spending one of
/// the five registration attempts per 15 minutes.
///
/// The sheet asked for a "display name" and sent it as `username`, where
/// only `[a-zA-Z0-9_-]` passes, and it allowed 8-character passwords against
/// the server's 12: "Alex Example" and a short password both ended in a bare
/// "Validation failed".
enum RegistrationFormRules {
    /// `PASSWORD_MIN_LENGTH`.
    static let passwordMinLength = 12
    /// `accountUsernameSchema`: 3 to 30 characters.
    static let usernameLength = 3 ... 30
    /// A self-chosen name may not take the managed-profile prefix.
    static let managedUsernamePrefix = "managed-"

    enum Issue: Equatable {
        case email, username, password, setupToken
    }

    /// The username as it is sent: surrounding whitespace dropped.
    static func normalizedUsername(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isValidUsername(_ raw: String) -> Bool {
        let name = normalizedUsername(raw)
        guard usernameLength.contains(name.count),
              !name.lowercased().hasPrefix(managedUsernamePrefix) else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
        }
    }

    /// The first field the server would refuse, in form order; `nil` sends.
    /// The setup token counts only where the server asked for it.
    static func firstIssue(
        email: String,
        username: String,
        password: String,
        setupRequired: Bool = false,
        setupToken: String = ""
    ) -> Issue? {
        if !RegistrationEmailValidator.isValid(email) { return .email }
        if !isValidUsername(username) { return .username }
        if password.count < passwordMinLength { return .password }
        if setupRequired, setupToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .setupToken }
        return nil
    }

    static func message(for issue: Issue) -> String {
        switch issue {
        case .email: String(localized: "onboarding.registration.email.invalid")
        case .username: String(localized: "onboarding.registration.usernameInvalid")
        case .password: String(localized: "onboarding.registration.passwordTooShortCount \(passwordMinLength)")
        case .setupToken: String(localized: "onboarding.registration.setup.required")
        }
    }

    /// The 1.50 refusal of a first account without (or with a wrong) setup
    /// token: 403 `auth.register.setup_required`.
    static func isSetupRequiredRefusal(_ error: HLError?) -> Bool {
        if case .server(403, "auth.register.setup_required", _) = error { return true }
        return false
    }
}

/// The setup-token field of the registration sheet, shown only when the
/// server reports `setupRequired` (server 1.50, no account yet). The token
/// is a secret: a secure field, never logged, sent once with the register
/// call.
struct RegistrationSetupTokenField: View {
    @Binding var token: String

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            Text("onboarding.registration.setup.body")
                .font(.hlFootnote)
                .foregroundStyle(HLText.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("onboarding.registration.setup.tokenLabel")
                .font(.hlCaption)
                .foregroundStyle(HLText.secondary)
            SecureField(String(localized: "onboarding.registration.setup.tokenLabel"), text: $token)
                .hlSecretEntry()
                .font(.hlHeadline)
                .hlFieldPlate()
                .accessibilityIdentifier("onboarding.registration.setupToken")
        }
    }
}
