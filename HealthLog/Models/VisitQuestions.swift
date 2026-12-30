import Foundation

/// **Questions for a visit (#311)**, prepared ahead of the server.
///
/// The server has no such field yet: neither 1.50.2 nor the 1.51 branch knows
/// `questions` on an encounter, and its write schemas refuse unknown keys. So
/// everything the app assumes about the contract stands in this file alone:
/// the feature key, the field's name, the shape of one question and that a
/// write replaces the whole list in order. Until a server lists
/// ``featureKey`` the card is not shown and nothing is sent.
public enum VisitQuestionsContract {
    /// Proposed name, not agreed with the server yet.
    public static let featureKey = ServerFeatureKey.encounterQuestions
    /// At most this many questions, and this long each (the reason's bound).
    public static let limit = 50
    public static let textLimit = 500

    public static func isOpen(defaults: UserDefaults = .standard) -> Bool {
        ServerFeatureKeys.isOpen(featureKey, defaults: defaults)
    }
}

/// One question the person wants to ask. Written by the person, never by the
/// app.
public struct VisitQuestion: Codable, Sendable, Equatable, Hashable {
    public var text: String
    public var done: Bool

    public init(text: String, done: Bool = false) {
        self.text = text
        self.done = done
    }
}

/// `questions` on a visit, read and written: the whole list in its order.
struct VisitQuestionsWire: Codable, Sendable, Equatable {
    let questions: [VisitQuestion]?
}

/// The edits of the list, apart from the view.
enum VisitQuestionList {
    /// `list` with `text` at its end; unchanged for a blank text or a full
    /// list.
    static func adding(_ text: String, to list: [VisitQuestion]) -> [VisitQuestion] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, list.count < VisitQuestionsContract.limit else { return list }
        return list + [VisitQuestion(text: String(trimmed.prefix(VisitQuestionsContract.textLimit)))]
    }

    static func toggling(_ index: Int, in list: [VisitQuestion]) -> [VisitQuestion] {
        guard list.indices.contains(index) else { return list }
        var changed = list
        changed[index].done.toggle()
        return changed
    }

    static func removing(_ index: Int, from list: [VisitQuestion]) -> [VisitQuestion] {
        guard list.indices.contains(index) else { return list }
        var changed = list
        changed.remove(at: index)
        return changed
    }
}
