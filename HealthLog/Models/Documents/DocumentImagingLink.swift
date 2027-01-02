import Foundation

/// One imaging exam a document is filed against (server 1.51,
/// `GET /api/documents/inbound/{id}` `imagingLinks`), oldest exam first.
/// The link itself is written from the exam (`documentIds`); the document
/// only names it. `modality` and `side` are the server's enum words: an
/// unknown modality reads as "Other imaging", an unknown side as none.
/// `performedAt` is the exam day at UTC midnight, read as a calendar day.
public struct DocumentImagingLink: Sendable, Equatable, Hashable, Identifiable, Decodable {
    public let examId: String
    public let modality: ImagingModality
    public let bodyPart: String?
    public let side: ImagingSide?
    public let performedAt: String

    public var id: String {
        examId
    }

    public init(examId: String, modality: ImagingModality, bodyPart: String? = nil, side: ImagingSide? = nil, performedAt: String) {
        self.examId = examId
        self.modality = modality
        self.bodyPart = bodyPart
        self.side = side
        self.performedAt = performedAt
    }

    private enum CodingKeys: String, CodingKey {
        case examId, modality, bodyPart, side, performedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        examId = try c.decode(String.self, forKey: .examId)
        let rawModality = try? c.decodeIfPresent(String.self, forKey: .modality)
        modality = rawModality.map(ImagingModality.init(wire:)) ?? .other
        bodyPart = ImagingExamWire.cleaned(try? c.decodeIfPresent(String.self, forKey: .bodyPart))
        side = (try? c.decodeIfPresent(String.self, forKey: .side)).flatMap(ImagingSide.init(rawValue:))
        performedAt = try c.decode(String.self, forKey: .performedAt)
    }

    /// The row title, built like an exam's: the kind, then body part and side.
    public var title: String {
        ImagingExam.title(modality: modality, bodyPart: bodyPart, side: side)
    }

    /// `imagingLinks` from a detail payload: absent (server before 1.51) and
    /// `null` (a grant without the labs section) are `nil`; a broken row
    /// costs that row only.
    static func decodeList<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>, forKey key: Key) -> [DocumentImagingLink]? {
        guard let rows = try? c.decodeIfPresent([ImagingLossy<DocumentImagingLink>].self, forKey: key) else {
            return nil
        }
        return rows.compactMap(\.value)
    }
}
