import Foundation

// MARK: - InboundDocumentDetail (document + staged facts)

/// A document PLUS its staged facts (the review payload). Shares every
/// ``InboundDocument`` field and adds ``facts``.
public struct InboundDocumentDetail: Decodable, Sendable, Equatable, Identifiable {
    public let document: InboundDocument
    public let facts: [ExtractedFact]
    /// #151 (server 1.46.0) — the staged facts may leave part of the
    /// document out (a part was cut or not read). Kept from the last
    /// extraction; `false` for an older server or a document never extracted.
    public internal(set) var extractionIncomplete: Bool
    /// #141 (v1.43) — related records; `nil` from an older server.
    public internal(set) var related: RelatedLinks?
    /// #227 (server 1.51) — the imaging exams this document is filed
    /// against, oldest first; `nil` from an older server or under a grant
    /// that does not cover the labs section.
    public internal(set) var imagingLinks: [DocumentImagingLink]?

    public var id: String {
        document.id
    }

    /// The persisted background summary (wire-wise detail-only; decoded onto the
    /// flattened ``document`` — see ``InboundDocument/summary``).
    public var summary: String? {
        document.resolvedSummary
    }

    /// ISO instant the persisted ``summary`` was generated.
    public var summaryGeneratedAt: String? {
        document.summaryGeneratedAt
    }

    /// The web's `labFactCount`: staged OBSERVATION facts the user has not
    /// rejected, confirmed or not.
    public var labFactCount: Int {
        InboundDocumentDetail.labFactCount(in: facts)
    }

    /// Pure counter so the screen can compute the same number from its own
    /// `facts` snapshot (and tests can pin it without a detail envelope).
    public static func labFactCount(in facts: [ExtractedFact]) -> Int {
        facts.filter { $0.factType == .observation && $0.status != .rejected }.count
    }

    /// The lab values that stand in Labs because the person confirmed them.
    /// Drives the "N Laborwerte" jump: a value still waiting for its review
    /// is not in Labs yet (#291).
    public static func confirmedLabFactCount(in facts: [ExtractedFact]) -> Int {
        facts.filter { $0.factType == .observation && $0.status == .approved }.count
    }

    /// The facts the person can decide about: still pending, and of a kind
    /// this build can show.
    public static func pendingFacts(in facts: [ExtractedFact]) -> [ExtractedFact] {
        facts.filter { $0.status == .pending && $0.factType != .unknown }
    }

    public init(document: InboundDocument, facts: [ExtractedFact], extractionIncomplete: Bool = false) {
        self.document = document
        self.facts = facts
        self.extractionIncomplete = extractionIncomplete
    }

    public init(from decoder: Decoder) throws {
        // The detail object flattens the document fields alongside `facts`, so
        // decode the document from the SAME container and pull `facts` out.
        document = try InboundDocument(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        facts = try c.decodeIfPresent([ExtractedFact].self, forKey: .facts) ?? []
        extractionIncomplete = (try? c.decodeIfPresent(Bool.self, forKey: .extractionIncomplete)) ?? false
        related = try? c.decodeIfPresent(RelatedLinks.self, forKey: .related)
        imagingLinks = DocumentImagingLink.decodeList(c, forKey: .imagingLinks)
    }

    private enum CodingKeys: String, CodingKey {
        case facts, extractionIncomplete, related, imagingLinks
    }
}
