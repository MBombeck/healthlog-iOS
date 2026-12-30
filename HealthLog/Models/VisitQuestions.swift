import Foundation

/// **Questions for a visit (#311, server 1.51.0).**
///
/// Every edit goes out on its own (`POST`, `PATCH` and `DELETE
/// /api/encounters/{id}/questions`) and is answered with the whole list, so
/// two devices never overwrite each other's lines. The app never sends the
/// list as a whole and therefore needs no `questionsRevision`, which a `PATCH`
/// of the visit must bring along with `questions`. Without the key the card is
/// not shown and nothing is sent; what waits in the outbox stays there
/// (``OutboxQueue/Operation/requiredFeature``).
public enum VisitQuestionsContract {
    public static let featureKey = ServerFeatureKey.encounterQuestions
    /// At most this many questions, and this many UTF-16 units each.
    public static let limit = 50
    public static let textLimit = 500

    /// The report entry that prints a visit's open questions.
    static let reportLeaf = "VISIT_QUESTIONS"

    public static func isOpen(defaults: UserDefaults = .standard) -> Bool {
        ServerFeatureKeys.isOpen(featureKey, defaults: defaults)
    }

    /// Questions can change while the visit is booked; afterwards the server
    /// keeps the list as it was.
    public static func isWritable(status: String?) -> Bool {
        status == "PLANNED"
    }

    /// `text` as the server takes it: without the space around it, cut at a
    /// whole character to the limit counted in UTF-16 units. `nil` for a blank.
    /// The field takes no more than that, so nothing typed is cut here unseen.
    static func trimmed(_ text: String) -> String? {
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .limited(toUTF16: textLimit)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}

/// One question the person wants to ask. Written by the person, never by the
/// app. `id` comes from the server; a question on its way there has none.
public struct VisitQuestion: Codable, Sendable, Equatable, Hashable {
    public var id: String?
    public var text: String
    public var done: Bool

    public init(id: String? = nil, text: String, done: Bool = false) {
        self.id = id
        self.text = text
        self.done = done
    }
}

/// `questions` on a visit. A missing field means "not read", never "none".
struct VisitQuestionsWire: Codable, Sendable, Equatable {
    let questions: [VisitQuestion]?
}

/// The answer to a write of one question: the list as it stands now.
struct VisitQuestionsAnswer: Decodable, Sendable, Equatable {
    let questions: [VisitQuestion]
}

/// One edit of the list and the request it is.
enum VisitQuestionEdit: Equatable, Sendable {
    /// `index` puts a removed question back where it stood; `nil` is the end.
    case add(text: String, done: Bool? = nil, index: Int? = nil)
    case tick(id: String, done: Bool)
    case remove(id: String)

    /// The body of `POST` and of `PATCH`; `DELETE` has none.
    struct Body: Encodable, Equatable {
        var text: String?
        var done: Bool?
        var index: Int?
        /// The app's own lasting name of an added question. The server keeps
        /// an idempotency key for a day; a question kept longer in the outbox
        /// is recognised by this one, whenever it arrives.
        var externalId: String?
    }

    var body: Body? {
        switch self {
        case let .add(text, done, index): Body(text: text, done: done, index: index)
        case let .tick(_, done): Body(done: done)
        case .remove: nil
        }
    }

    /// The list as it reads once the server has taken this edit.
    func applied(to list: [VisitQuestion]) -> [VisitQuestion] {
        var changed = list
        switch self {
        case let .add(text, done, index):
            changed.insert(VisitQuestion(text: text, done: done ?? false), at: min(index ?? list.count, list.count))
        case let .tick(id, done):
            if let at = list.firstIndex(where: { $0.id == id }) { changed[at].done = done }
        case let .remove(id):
            changed.removeAll { $0.id == id }
        }
        return changed
    }
}

/// How the server refused a write of a question.
enum VisitQuestionRefusal: Equatable {
    /// The visit is no longer booked.
    case locked
    /// The question was deleted on another device.
    case gone
    /// The list holds 50 already.
    case full

    init?(_ error: Error) {
        guard case let HLError.server(_, code, _) = error else { return nil }
        switch code {
        case "encounter.questions-locked": self = .locked
        case "encounter.question-not-found": self = .gone
        case "encounter.questions-limit": self = .full
        default: return nil
        }
    }
}
