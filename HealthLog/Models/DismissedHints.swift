import Foundation

/// A one-time hint the account can close (server 1.50.0, #203, feature
/// key `account.dismissed-hints`).
///
/// The server keeps the closed ids in `dismissedHints` on `/api/auth/me`. An
/// id is a family, or `family.member`; a hint is closed when its id or its
/// family is listed. Only the families the server registers exist here, so
/// the app can never send an id the server answers with 422.
public struct DismissedHint: Hashable, Sendable {
    /// The families of the server's registry
    /// (`src/lib/hints/dismissible-hints.ts`).
    public enum Family: String, CaseIterable, Sendable {
        /// The timeline's readiness card.
        case timelineReadiness = "timeline-readiness"
        /// The hint that AI could be set up.
        case aiSetup = "ai-setup"
        /// The AI consent request on the Insights overview.
        case aiConsentRequest = "ai-consent-request"
        /// The note on the correlation surface about the seasonal adjustment.
        case correlationSeasonal = "correlation-seasonal"
        /// The machine-translation banner, per language.
        case i18nBanner = "i18n-banner"
        /// The getting-started checklist: the whole card or one row.
        case gettingStarted = "getting-started"
        /// The "what changed since your last panel" lab card, per newest
        /// panel: `labs-changes.<latestDate>` (server #1644). A newer panel
        /// has another day and so another id: the card comes back.
        case labsChanges = "labs-changes"
    }

    public let family: Family
    /// `fr` of `i18n-banner.fr`; `nil` for the family itself.
    public let member: String?

    /// The family itself.
    public init(_ family: Family) {
        self.family = family
        member = nil
    }

    /// One member of a family. `nil` when the member is not one the server
    /// accepts (`[A-Za-z0-9:_-]{1,64}`), so no such id is ever built.
    public init?(_ family: Family, member: String) {
        guard Self.isValidMember(member) else { return nil }
        self.family = family
        self.member = member
    }

    /// The id on the wire: `ai-setup`, `i18n-banner.fr`.
    public var id: String {
        member.map { "\(family.rawValue).\($0)" } ?? family.rawValue
    }

    static func isValidMember(_ member: String) -> Bool {
        (1 ... 64).contains(member.utf8.count) && member.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == ":" || scalar == "_" || scalar == "-")
        }
    }
}

/// The rules of the closed-hints list, the server's own
/// (`isHintDismissed`, `nextDismissedHints`).
public enum DismissedHints {
    /// The most ids one account keeps; the oldest fall away beyond it.
    public static let maximum = 200

    /// Closed when the hint's id or its family is listed.
    public static func isDismissed(_ hint: DismissedHint, in list: some Collection<String>) -> Bool {
        list.contains(hint.id) || list.contains(hint.family.rawValue)
    }

    /// The list after a change: `restore` removed (a family takes its
    /// members with it), `dismiss` added once each, newest last.
    public static func next(_ current: [String], dismiss: [String] = [], restore: [String] = []) -> [String] {
        var kept = current.filter { id in
            !restore.contains { id == $0 || id.hasPrefix("\($0).") }
        }
        for id in dismiss where !kept.contains(id) {
            kept.append(id)
        }
        return Array(kept.suffix(maximum))
    }
}

/// `dismissedHints` of `GET /api/auth/me`; absent on a server before 1.50.0.
struct AuthMeDismissedHints: Decodable, Sendable {
    let dismissedHints: [String]?

    private enum CodingKeys: String, CodingKey {
        case dismissedHints
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dismissedHints = try? container.decodeIfPresent([String].self, forKey: .dismissedHints)
    }
}

/// The answer of `PATCH /api/auth/me/dismissed-hints`: the stored list.
struct DismissedHintsAnswer: Decodable, Sendable {
    let dismissedHints: [String]
}

/// The body of the PATCH; a list that is empty is left out.
struct DismissedHintsPatch: Encodable, Sendable, Equatable {
    let dismiss: [String]?
    let restore: [String]?

    init(dismiss: [String], restore: [String]) {
        self.dismiss = dismiss.isEmpty ? nil : dismiss
        self.restore = restore.isEmpty ? nil : restore
    }
}
