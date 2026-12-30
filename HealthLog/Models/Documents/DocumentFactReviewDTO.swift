import Foundation

// The review of a document's staged facts (#291). `POST …/confirm` is the
// only way a value read off a document reaches Labs, the conditions or the
// medications; `PATCH …/facts/{factId}` corrects a value first and clears its
// `needsReview`.

/// One decision of the person about one fact. A fact without a decision stays
/// pending; the server is never told to discard what was only left open.
struct DocumentFactDecision: Encodable, Equatable {
    enum Action: String, Encodable {
        case approve
        case reject
    }

    let factId: String
    let action: Action
    /// The marker the person chose, where it is not the one the server found.
    var biomarkerId: String?
    /// `false` keeps the printed name from becoming another spelling of the
    /// chosen marker. The server remembers it otherwise.
    var rememberAlias: Bool?
}

struct DocumentFactConfirmRequest: Encodable, Equatable {
    let decisions: [DocumentFactDecision]
}

/// What became of each decision. A fact that is in none of the lists had been
/// decided before (an answer that got lost, another device).
struct DocumentFactConfirmResult: Decodable, Equatable {
    struct Approved: Decodable, Equatable {
        let factId: String
        /// `labResult`, `illnessEpisode` or `medication`; kept raw.
        let recordType: String
    }

    struct Failed: Decodable, Equatable {
        let factId: String
        let reason: String
    }

    let approved: [Approved]
    let rejected: [String]
    let needsReview: [String]
    let failed: [Failed]

    /// The facts the answer says something about.
    var answeredIDs: Set<String> {
        Set(approved.map(\.factId) + rejected + needsReview + failed.map(\.factId))
    }

    init(approved: [Approved] = [], rejected: [String] = [], needsReview: [String] = [], failed: [Failed] = []) {
        self.approved = approved
        self.rejected = rejected
        self.needsReview = needsReview
        self.failed = failed
    }
}
