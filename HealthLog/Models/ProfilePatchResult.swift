import Foundation

// The partial-save half of the profile write answer.

/// One field the server skipped on a partial profile save — an element of
/// `rejectedFields` in the `PATCH /api/user/profile` / `PUT /api/auth/profile`
/// 200 answer (server `SanitisedZodIssue`, `src/lib/api-response.ts`):
/// `{ path, code, message }`, `path` being the Zod path joined with `.`.
///
/// `code` is the validator code (`too_big`, `too_small`, `invalid_type`, …) or
/// `rate_limited` for an email change past the hourly budget. `message` is the
/// server's machine prose — kept for logs, never shown verbatim; the app
/// localizes from `path` + `code`.
public struct ProfileRejectedField: Decodable, Sendable, Equatable, Hashable {
    public let path: String
    public let code: String
    public let message: String?

    public init(path: String, code: String, message: String? = nil) {
        self.path = path
        self.code = code
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case path, code, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        // Tolerant beyond the published contract: a missing code still names
        // the field — the person learns WHICH value did not land.
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

/// The `PATCH /api/user/profile` 200 answer: the profile after the patch plus
/// the fields that were NOT written. `rejectedFields` is absent on a clean
/// save, so ``isPartial`` is the one question a caller asks.
public struct ProfilePatchResult: Decodable, Sendable, Equatable {
    public let profile: UserProfile
    public let rejectedFields: [ProfileRejectedField]
    /// Whether the account holds an insurance number after the save. The
    /// PATCH answer carries this flag instead of the decrypted KVNR
    /// (`src/app/api/user/profile/route.ts`); `nil` when the key is absent.
    public let hasInsuranceNumber: Bool?
    /// Whether the answer carried `insuranceNumberCountry` and
    /// `insuranceGroupNumber` (server 1.50.0). A server without them leaves
    /// the held values standing; with them, they are the stored truth.
    public let carriesInsuranceCountry: Bool

    public var isPartial: Bool {
        !rejectedFields.isEmpty
    }

    public init(
        profile: UserProfile,
        rejectedFields: [ProfileRejectedField] = [],
        hasInsuranceNumber: Bool? = nil,
        carriesInsuranceCountry: Bool = false
    ) {
        self.profile = profile
        self.rejectedFields = rejectedFields
        self.hasInsuranceNumber = hasInsuranceNumber
        self.carriesInsuranceCountry = carriesInsuranceCountry
    }

    private enum CodingKeys: String, CodingKey {
        case rejectedFields, hasInsuranceNumber, insuranceNumberCountry
    }

    public init(from decoder: Decoder) throws {
        // The profile fields and `rejectedFields` share one object.
        profile = try UserProfile(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rejectedFields = try c.decodeLossyArray(ProfileRejectedField.self, forKey: .rejectedFields)
        hasInsuranceNumber = try? c.decodeIfPresent(Bool.self, forKey: .hasInsuranceNumber)
        carriesInsuranceCountry = c.contains(.insuranceNumberCountry)
    }

    /// The profile after this save, merged onto the one the app held.
    ///
    /// The PATCH answer is not a whole profile: it carries neither
    /// `avatarUrl` (no profile route selects it) nor the decrypted
    /// `insuranceNumber` (only `hasInsuranceNumber`). Taking the answer as is
    /// emptied the KVNR field and dropped the photo after every save, the
    /// time-format switch included. Every other field comes from the answer.
    ///
    /// The KVNR: the answer's own value when it has one; none when the server
    /// says the account holds none; the value this patch sent (in the
    /// server's stored form) when the save wrote it; otherwise the old one.
    public func merged(onto previous: UserProfile?, patch: ProfilePatch) -> UserProfile {
        let answer = profile
        let avatarUrl = answer.avatarUrl ?? previous?.avatarUrl
        let insuranceNumber: String? = if let sent = answer.insuranceNumber {
            sent
        } else if hasInsuranceNumber == false {
            nil
        } else if case let .some(sent) = patch.insuranceNumber,
                  !rejectedFields.contains(where: { $0.path == "insuranceNumber" })
        {
            sent.flatMap(Self.storedInsuranceNumber)
        } else {
            previous?.insuranceNumber
        }
        let country = carriesInsuranceCountry ? answer.insuranceNumberCountry : previous?.insuranceNumberCountry
        let groupNumber = carriesInsuranceCountry ? answer.insuranceGroupNumber : previous?.insuranceGroupNumber
        // The answer has no display form. The held one stands while number
        // and country do; otherwise none, until the next read brings it.
        let unchanged = insuranceNumber == previous?.insuranceNumber
            && country == previous?.insuranceNumberCountry
        return UserProfile(
            username: answer.username,
            displayName: answer.displayName,
            email: answer.email,
            avatarUrl: avatarUrl,
            dateOfBirth: answer.dateOfBirth,
            gender: answer.gender,
            heightCm: answer.heightCm,
            locale: answer.locale,
            timezone: answer.timezone,
            moodReminderEnabled: answer.moodReminderEnabled,
            fullName: answer.fullName,
            insurerName: answer.insurerName,
            insuranceNumber: insuranceNumber,
            insurerIkNumber: answer.insurerIkNumber,
            timeFormat: answer.timeFormat,
            dateFormat: answer.dateFormat,
            insuranceNumberCountry: country,
            insuranceGroupNumber: groupNumber,
            insuranceNumberDisplay: unchanged ? previous?.insuranceNumberDisplay : nil
        )
    }

    /// The KVNR as the server stores it: whitespace removed, upper case
    /// (`normaliseKvnr`); empty means none.
    static func storedInsuranceNumber(_ raw: String) -> String? {
        let cleaned = raw.filter { !$0.isWhitespace }.uppercased()
        return cleaned.isEmpty ? nil : cleaned
    }
}
