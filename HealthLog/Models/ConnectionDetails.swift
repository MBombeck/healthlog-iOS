import Foundation

/// What a person enters to connect a source without a sign-in: the address
/// of their own instance and a key.
///
/// Put together when the form is sent. It goes to the server once, which stores it
/// encrypted and never sends it back; nothing here is written to disk. It
/// describes itself without its content, so no log line and no failure text
/// can carry the key.
public struct ConnectionDetails: Sendable, Equatable {
    /// Garmin's two services. A key for one means nothing to the other.
    public enum Region: String, Sendable, CaseIterable, Codable {
        case global
        case china
    }

    /// The validities Garmin Connect offers for a key, in days.
    public static let validityChoices = [30, 90, 180, 365]

    public var address: String
    public var key: String
    /// `nil`: the person does not know.
    public var validityDays: Int?
    public var region: Region

    public init(
        address: String = "",
        key: String = "",
        validityDays: Int? = nil,
        region: Region = .global
    ) {
        self.address = address
        self.key = key
        self.validityDays = validityDays
        self.region = region
    }

    /// What the form holds: the draft and the key beside it.
    public init(_ draft: ConnectionDraft, key: String) {
        self.init(address: draft.address, key: key, validityDays: draft.validityDays, region: draft.region)
    }

    /// Without the spaces and line breaks a copy brings along.
    public var trimmed: ConnectionDetails {
        var copy = self
        copy.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    /// Whether everything `provider` asks for is there.
    public func isComplete(for provider: ConnectionProvider) -> Bool {
        let entered = trimmed
        return provider.fields.allSatisfy { field in
            switch field {
            case .address: !entered.address.isEmpty
            case let .key(isOptional): isOptional || !entered.key.isEmpty
            case .validity, .region: true
            }
        }
    }
}

extension ConnectionDetails: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "ConnectionDetails(withheld)"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: [:])
    }
}

/// What a person typed into a connection's forms that is no secret, kept by
/// the ``ConnectionStore`` until it is saved or the account signs out. A key
/// and a client secret have no field here on purpose: they go with the view.
public struct ConnectionDraft: Sendable, Equatable {
    public var address = ""
    public var validityDays: Int?
    public var region: ConnectionDetails.Region = .global
    public var clientID = ""

    public init() {}

    public var isEmpty: Bool {
        self == ConnectionDraft()
    }
}
