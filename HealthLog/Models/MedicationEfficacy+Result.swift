import Foundation

/// **The result sentence of the effect view.**
///
/// Server 1.50.0 (#205, feature key `medication.efficacy-result`) adds
/// `targets[].result` to `GET /api/medications/{id}/efficacy`: the
/// before/after comparison in one sentence, worded by the server in the
/// reader's language, and the direction it describes. The app shows `text`
/// as it comes and words nothing of its own beside it.
///
/// `direction` is `lower`, `higher`, `unchanged` or `null`. Null means one
/// side of the start has too few readings, and `text` then says which side
/// is short or asks for a start date. The field describes, it never says
/// whether the medication works.
///
/// Decoding is tolerant: a server before 1.50 sends no `result`, and an
/// unexpected shape costs the sentence, never the efficacy card.
public extension MedicationEfficacyDTO.Target {
    struct EffectResult: Decodable, Sendable, Equatable {
        /// `lower` | `higher` | `unchanged`, kept as the raw literal so a
        /// later value degrades to no sign instead of a failed decode.
        public let direction: String?
        public let text: String?

        public init(direction: String?, text: String?) {
            self.direction = direction
            self.text = text
        }

        public init(from decoder: any Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            direction = try? container?.decodeIfPresent(String.self, forKey: .direction)
            text = try? container?.decodeIfPresent(String.self, forKey: .text)
        }

        private enum CodingKeys: String, CodingKey {
            case direction
            case text
        }
    }

    /// The server's sentence, or `nil` when there is none to show.
    var resultText: String? {
        guard let text = result?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}
