import Foundation

// The emergency profile (`GET` and `PATCH /api/anamnesis/emergency`, dev
// #280): the facts the emergency card and the first page of the doctor
// report are made of. The vocabularies and the length caps are the server's
// (`src/lib/validations/emergency-profile.ts`).

/// `EmergencyBloodType`.
public enum EmergencyBloodType: String, Codable, Sendable, Equatable, Hashable, CaseIterable, TolerantServerEnum {
    case aPositive = "A_POS"
    case aNegative = "A_NEG"
    case bPositive = "B_POS"
    case bNegative = "B_NEG"
    case abPositive = "AB_POS"
    case abNegative = "AB_NEG"
    case oPositive = "O_POS"
    case oNegative = "O_NEG"
    case unknown = "UNKNOWN"
    /// A value this build does not know. Shown as not readable, never sent.
    case unrecognized = "__UNRECOGNIZED__"

    public static let unknownFallback = EmergencyBloodType.unrecognized
    public static let wireVocabulary: StaticString = "emergency blood type"
    public static let choices = allCases.filter { $0 != .unrecognized }
}

/// `OrganDonorStatus`.
public enum OrganDonorStatus: String, Codable, Sendable, Equatable, Hashable, CaseIterable, TolerantServerEnum {
    case yes = "YES"
    case no = "NO"
    case unknown = "UNKNOWN"
    case unrecognized = "__UNRECOGNIZED__"

    public static let unknownFallback = OrganDonorStatus.unrecognized
    public static let wireVocabulary: StaticString = "organ donor status"
    public static let choices = allCases.filter { $0 != .unrecognized }
}

/// `AdvanceDirectiveStatus`.
public enum AdvanceDirectiveStatus: String, Codable, Sendable, Equatable, Hashable, CaseIterable, TolerantServerEnum {
    case exists = "EXISTS"
    case noDirective = "NONE"
    case unknown = "UNKNOWN"
    case unrecognized = "__UNRECOGNIZED__"

    public static let unknownFallback = AdvanceDirectiveStatus.unrecognized
    public static let wireVocabulary: StaticString = "advance directive status"
    public static let choices = allCases.filter { $0 != .unrecognized }
}

/// One free-text field as the server read it. A stored text it cannot
/// decrypt is told apart from an empty field, so the app never shows it as
/// missing.
public enum EmergencyText: Sendable, Equatable, Hashable {
    case empty
    case unreadable
    case text(String)

    init(value: String?, unreadable: Bool) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if unreadable {
            self = .unreadable
        } else {
            self = trimmed.isEmpty ? .empty : .text(trimmed)
        }
    }

    /// The text to edit; an unreadable one starts as an empty field.
    public var editable: String {
        if case let .text(value) = self { return value }
        return ""
    }
}

/// The answer of the read and of the write (`EmergencyProfileDto`).
public struct EmergencyProfile: Decodable, Sendable, Equatable {
    public let bloodType: EmergencyBloodType?
    public let organDonor: OrganDonorStatus?
    public let advanceDirective: AdvanceDirectiveStatus?
    public let contacts: EmergencyText
    public let implants: EmergencyText
    public let note: EmergencyText

    public init(
        bloodType: EmergencyBloodType? = nil,
        organDonor: OrganDonorStatus? = nil,
        advanceDirective: AdvanceDirectiveStatus? = nil,
        contacts: EmergencyText = .empty,
        implants: EmergencyText = .empty,
        note: EmergencyText = .empty
    ) {
        self.bloodType = bloodType
        self.organDonor = organDonor
        self.advanceDirective = advanceDirective
        self.contacts = contacts
        self.implants = implants
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case bloodType, organDonor, advanceDirective
        case contacts, contactsUnreadable, implants, implantsUnreadable, note, noteUnreadable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bloodType = try c.decodeIfPresent(EmergencyBloodType.self, forKey: .bloodType)
        organDonor = try c.decodeIfPresent(OrganDonorStatus.self, forKey: .organDonor)
        advanceDirective = try c.decodeIfPresent(AdvanceDirectiveStatus.self, forKey: .advanceDirective)
        func text(_ value: CodingKeys, _ unreadable: CodingKeys) throws -> EmergencyText {
            try EmergencyText(
                value: c.decodeIfPresent(String.self, forKey: value),
                unreadable: c.decodeIfPresent(Bool.self, forKey: unreadable) ?? false
            )
        }
        contacts = try text(.contacts, .contactsUnreadable)
        implants = try text(.implants, .implantsUnreadable)
        note = try text(.note, .noteUnreadable)
    }
}

/// `PATCH /api/anamnesis/emergency`: only what changed is sent. The web sends
/// all three texts on every save; that would clear a stored text the server
/// could not read. An untouched field stays out of this body.
public struct EmergencyProfilePatch: Encodable, Sendable, Equatable {
    public var bloodType: RecordPatchField<EmergencyBloodType> = .unchanged
    public var organDonor: RecordPatchField<OrganDonorStatus> = .unchanged
    public var advanceDirective: RecordPatchField<AdvanceDirectiveStatus> = .unchanged
    public var contacts: RecordPatchField<String> = .unchanged
    public var implants: RecordPatchField<String> = .unchanged
    public var note: RecordPatchField<String> = .unchanged

    public init() {}

    public var isEmpty: Bool {
        self == EmergencyProfilePatch()
    }

    private enum CodingKeys: String, CodingKey {
        case bloodType, organDonor, advanceDirective, contacts, implants, note
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try bloodType.encode(into: &c, forKey: .bloodType)
        try organDonor.encode(into: &c, forKey: .organDonor)
        try advanceDirective.encode(into: &c, forKey: .advanceDirective)
        try contacts.encode(into: &c, forKey: .contacts)
        try implants.encode(into: &c, forKey: .implants)
        try note.encode(into: &c, forKey: .note)
    }
}

/// The edit sheet's state.
public struct EmergencyProfileDraft: Sendable, Equatable {
    public static let contactsMax = 2000
    public static let implantsMax = 1000
    public static let noteMax = 2000

    public var bloodType: EmergencyBloodType?
    public var organDonor: OrganDonorStatus?
    public var advanceDirective: AdvanceDirectiveStatus?
    public var contacts: String
    public var implants: String
    public var note: String

    public init(_ profile: EmergencyProfile) {
        bloodType = profile.bloodType
        organDonor = profile.organDonor
        advanceDirective = profile.advanceDirective
        contacts = profile.contacts.editable
        implants = profile.implants.editable
        note = profile.note.editable
    }

    /// What differs from the stored profile.
    public func patch(from profile: EmergencyProfile) -> EmergencyProfilePatch {
        let stored = EmergencyProfileDraft(profile)
        var patch = EmergencyProfilePatch()
        patch.bloodType = Self.change(bloodType, from: stored.bloodType)
        patch.organDonor = Self.change(organDonor, from: stored.organDonor)
        patch.advanceDirective = Self.change(advanceDirective, from: stored.advanceDirective)
        patch.contacts = Self.change(contacts, from: stored.contacts, max: Self.contactsMax)
        patch.implants = Self.change(implants, from: stored.implants, max: Self.implantsMax)
        patch.note = Self.change(note, from: stored.note, max: Self.noteMax)
        return patch
    }

    private static func change<Value: Equatable>(_ value: Value?, from stored: Value?) -> RecordPatchField<Value> {
        guard value != stored else { return .unchanged }
        return value.map { .set($0) } ?? .clear
    }

    private static func change(_ text: String, from stored: String, max: Int) -> RecordPatchField<String> {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
        guard trimmed != stored else { return .unchanged }
        return trimmed.isEmpty ? .clear : .set(trimmed)
    }
}
