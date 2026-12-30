import Foundation

/// `GET` and `PATCH /api/anamnesis/emergency` (#280).
///
/// No outbox, like the other answers of About me: an edit is a deliberate act
/// on an open sheet, and a failure stays on that sheet. The routes serve the
/// person's own record and a managed profile's guardian; everyone else gets a
/// 403 (``isUnavailable(_:)``).
public actor EmergencyProfileRepository {
    public static let path = "/api/anamnesis/emergency"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func profile() async throws -> EmergencyProfile {
        let request: APIRequest<EmergencyProfile> = .get(Self.path)
        return try await api.send(request)
    }

    /// Writes the changed fields and returns the profile as it now stands.
    public func update(_ patch: EmergencyProfilePatch) async throws -> EmergencyProfile {
        let request: APIRequest<EmergencyProfile> = try .patch(Self.path, body: patch)
        return try await api.send(request)
    }

    /// The profile is not there for this person: a server without the route,
    /// or somebody else's record. The page then shows no card at all.
    public nonisolated static func isUnavailable(_ error: Error) -> Bool {
        guard case let HLError.server(status, _, _) = error else { return false }
        return status == 403 || status == 404
    }
}
