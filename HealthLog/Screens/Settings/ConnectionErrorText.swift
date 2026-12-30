import Foundation

/// The sentence a connection page shows for a failed action, the same for
/// every provider.
///
/// The server words its refusals in English and in its own terms ("Dawarich
/// did not accept this API key"), and each provider has its own codes for the
/// same few things. A person needs to know which of them it was: the details
/// were refused, the provider is silent, it was too soon, or the address
/// cannot be used. Any other refusal gets the app's general sentence, never
/// the server's.
enum ConnectionErrorText {
    /// What a refusal is about, read from the server's code.
    enum Cause: Equatable {
        case refused
        case unreachable
        case tooSoon
        case address
        case privateAddress
        /// The server refused what was entered and did not say why.
        case checkEntries
        /// Any other refusal.
        case declined
    }

    private static let causes: [String: Cause] = [
        "credentials_rejected": .refused,
        "not_configured": .refused,
        "garmin.key_refused": .refused,
        "dawarich.credentials_rejected": .refused,
        "connection_failed": .unreachable,
        "timeout": .unreachable,
        "upstream_error": .unreachable,
        "upstream_invalid_json": .unreachable,
        "garmin.unreachable": .unreachable,
        "dawarich.unreachable": .unreachable,
        "rate_limited": .tooSoon,
        "rate_limited_self": .tooSoon,
        "garmin.rate_limited": .tooSoon,
        "dawarich.rate_limited": .tooSoon,
        "dawarich.invalid": .address,
        "dawarich.home_place_unknown": .declined,
        "private_origin_not_approved": .privateAddress,
        "url_not_public": .privateAddress
    ]

    static func cause(of error: HLError) -> Cause? {
        switch error {
        case .rateLimited:
            .tooSoon
        case let .server(status, code, _):
            if let known = code.flatMap({ causes[$0] }) {
                known
            } else if status == 422 {
                .checkEntries
            } else if (400 ... 499).contains(status) {
                .declined
            } else {
                nil
            }
        default:
            nil
        }
    }

    static func sentence(for error: HLError, provider: ConnectionProvider) -> String {
        let name = provider.displayName
        return switch cause(of: error) {
        case .refused: String(localized: "connection.error.refused \(name)")
        case .unreachable: String(localized: "connection.error.unreachable \(name)")
        case .tooSoon: String(localized: "connection.error.tooSoon")
        case .address: String(localized: "connection.error.address \(name)")
        case .privateAddress: String(localized: "connection.error.privateAddress \(name)")
        case .checkEntries: String(localized: "connection.error.checkEntries \(name)")
        case .declined: String(localized: "The server didn't accept this. Please check your entry and try again.")
        case nil: error.userFacingDescription
        }
    }
}
