import Foundation

/// A profile write in which nothing was saved: the `422` of
/// `PATCH /api/user/profile` (`profile.update.nothingSaved`), which names
/// every refused field under `details.issues[]` in the same
/// `{ path, code, message }` shape as the 200's `rejectedFields`.
///
/// An auto-saved form often sends one field alone (the insurance number, its
/// country); its refusal is this 422, not a partial 200. Carrying the issues
/// lets the form put the reason under that field instead of a banner.
public struct ProfileWriteRefusal: Error, Sendable, Equatable {
    public let fields: [ProfileRejectedField]

    public init(fields: [ProfileRejectedField]) {
        self.fields = fields
    }

    static let routePath = "/api/user/profile"

    /// The typed refusal for a response of the profile route, or `nil` (any
    /// other route or status, or a 422 that names no field).
    static func from(path: String, status: Int, body: Data) -> Self? {
        guard status == 422, path == routePath else { return nil }
        let decoded = try? JSONDecoder().decode(Body.self, from: body)
        let fields = decoded?.details?.issues ?? []
        return fields.isEmpty ? nil : Self(fields: fields)
    }

    private struct Body: Decodable {
        struct Details: Decodable {
            let issues: [ProfileRejectedField]

            private enum CodingKeys: String, CodingKey {
                case issues
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                issues = try c.decodeLossyArray(ProfileRejectedField.self, forKey: .issues)
            }
        }

        let details: Details?
    }
}
