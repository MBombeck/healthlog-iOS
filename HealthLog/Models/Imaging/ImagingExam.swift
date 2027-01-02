import Foundation

/// The kind of an imaging exam (server 1.50.0, `records.imaging`). The server
/// list only grows, so a word this build does not know is kept as it came
/// (``unrecognized(_:)``): the row reads "Other imaging", and an edit that
/// does not touch the type never sends it back changed.
public enum ImagingModality: Hashable, Sendable, Identifiable {
    case mri
    case ct
    case xRay
    case ultrasound
    case mammography
    case other
    case unrecognized(String)

    /// The kinds a new exam can be recorded as, in the server's order.
    public static let known: [ImagingModality] = [.mri, .ct, .xRay, .ultrasound, .mammography, .other]

    public init(wire raw: String) {
        switch raw {
        case "MRI": self = .mri
        case "CT": self = .ct
        case "X_RAY": self = .xRay
        case "ULTRASOUND": self = .ultrasound
        case "MAMMOGRAPHY": self = .mammography
        case "OTHER": self = .other
        default:
            UnknownServerEnumLog.noteFirstSighting(
                of: raw, vocabulary: "ImagingModality", consequence: "shown as other imaging, kept on edit"
            )
            self = .unrecognized(raw)
        }
    }

    public var wire: String {
        switch self {
        case .mri: "MRI"
        case .ct: "CT"
        case .xRay: "X_RAY"
        case .ultrasound: "ULTRASOUND"
        case .mammography: "MAMMOGRAPHY"
        case .other: "OTHER"
        case let .unrecognized(raw): raw
        }
    }

    public var id: String {
        wire
    }

    /// The web's `imaging.modality.*` wording.
    public var label: String {
        switch self {
        case .mri: String(localized: "imaging.modality.MRI")
        case .ct: String(localized: "imaging.modality.CT")
        case .xRay: String(localized: "imaging.modality.X_RAY")
        case .ultrasound: String(localized: "imaging.modality.ULTRASOUND")
        case .mammography: String(localized: "imaging.modality.MAMMOGRAPHY")
        case .other, .unrecognized: String(localized: "imaging.modality.OTHER")
        }
    }
}

/// The side of the body an exam was of; `nil` on the exam when not sided.
/// A side word this build does not know reads as no side.
public enum ImagingSide: String, CaseIterable, Sendable, Identifiable {
    case left = "LEFT"
    case right = "RIGHT"
    case both = "BOTH"

    public var id: String {
        rawValue
    }

    /// The web's `imaging.side.*` wording (lower case, it follows the body part).
    public var label: String {
        switch self {
        case .left: String(localized: "imaging.side.LEFT")
        case .right: String(localized: "imaging.side.RIGHT")
        case .both: String(localized: "imaging.side.BOTH")
        }
    }
}

/// A vault document filed against an exam. On a grant without the documents
/// section the server sends only the id: `label`, `date` and `mimeType` are
/// `null` and `redacted` is true.
public struct ImagingExamDocument: Sendable, Equatable, Hashable, Identifiable, Decodable {
    public let id: String
    public let label: String?
    /// The filing date, a calendar day (``CalendarDate``).
    public let date: String?
    public let mimeType: String?
    public let redacted: Bool

    public init(id: String, label: String? = nil, date: String? = nil, mimeType: String? = nil, redacted: Bool = false) {
        self.id = id
        self.label = label
        self.date = date
        self.mimeType = mimeType
        self.redacted = redacted
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, date, mimeType, redacted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try? c.decodeIfPresent(String.self, forKey: .label)
        date = try? c.decodeIfPresent(String.self, forKey: .date)
        mimeType = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        // An absent flag on a row without a label is still a hidden file.
        redacted = (try? c.decodeIfPresent(Bool.self, forKey: .redacted)) ?? (label == nil)
    }

    /// The file can be named and opened here.
    public var isVisible: Bool {
        !redacted && label != nil
    }
}

/// One imaging exam (`ImagingExam`, server 1.50.0). `performedAt` is the exam
/// day at UTC midnight and is read as a calendar day (``CalendarDate``), never
/// in the device zone.
public struct ImagingExam: Sendable, Equatable, Hashable, Identifiable, Decodable {
    public let id: String
    public let modality: ImagingModality
    public let performedAt: String
    public let side: ImagingSide?
    public let bodyPart: String?
    public let facility: String?
    public let requestingDoctor: String?
    public let conclusion: String?
    public let documents: [ImagingExamDocument]
    public let createdAt: String?
    public let updatedAt: String?

    public init(
        id: String,
        modality: ImagingModality,
        performedAt: String,
        side: ImagingSide? = nil,
        bodyPart: String? = nil,
        facility: String? = nil,
        requestingDoctor: String? = nil,
        conclusion: String? = nil,
        documents: [ImagingExamDocument] = [],
        createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.modality = modality
        self.performedAt = performedAt
        self.side = side
        self.bodyPart = bodyPart
        self.facility = facility
        self.requestingDoctor = requestingDoctor
        self.conclusion = conclusion
        self.documents = documents
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, modality, performedAt, side, bodyPart, facility, requestingDoctor, conclusion
        case documents, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        modality = try ImagingModality(wire: c.decode(String.self, forKey: .modality))
        performedAt = try c.decode(String.self, forKey: .performedAt)
        side = (try? c.decodeIfPresent(String.self, forKey: .side)).flatMap { $0 }.flatMap(ImagingSide.init(rawValue:))
        bodyPart = Self.text(c, .bodyPart)
        facility = Self.text(c, .facility)
        requestingDoctor = Self.text(c, .requestingDoctor)
        conclusion = Self.text(c, .conclusion)
        documents = ((try? c.decodeIfPresent([ImagingLossy<ImagingExamDocument>].self, forKey: .documents)) ?? [])
            .compactMap(\.value)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    private static func text(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        guard let raw = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The exam day as `YYYY-MM-DD` (its UTC date), `nil` when unreadable.
    public var dayKey: String? {
        CalendarDate.components(performedAt).map { parts in
            String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
    }

    /// Noon of the exam day in `calendar`'s zone, for pickers and formatters.
    public func localDay(calendar: Calendar = .current) -> Date? {
        CalendarDate.localDay(performedAt, calendar: calendar)
    }

    /// The row title, as the web builds it: the kind, then body part and side
    /// ("MRI, knee left").
    public var title: String {
        Self.title(modality: modality, bodyPart: bodyPart, side: side)
    }

    /// The title from its parts, shared with a document's link to an exam.
    public static func title(modality: ImagingModality, bodyPart: String?, side: ImagingSide?) -> String {
        let place = [bodyPart, side?.label].compactMap { $0 }.joined(separator: " ")
        return place.isEmpty ? modality.label : "\(modality.label), \(place)"
    }
}

/// `GET /api/imaging` → `{ exams: [...] }`. A broken row costs that row only.
public struct ImagingExamList: Sendable, Decodable {
    public let exams: [ImagingExam]

    private enum CodingKeys: String, CodingKey {
        case exams
    }

    public init(exams: [ImagingExam]) {
        self.exams = exams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exams = ((try? c.decodeIfPresent([ImagingLossy<ImagingExam>].self, forKey: .exams)) ?? []).compactMap(\.value)
    }
}

struct ImagingLossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// The server's text bounds (`IMAGING_TEXT_MAX`), so the form refuses what
/// the server would.
public enum ImagingTextLimit {
    public static let bodyPart = 80
    public static let facility = 120
    public static let requestingDoctor = 120
    public static let conclusion = 2000
    /// The link service's cap on filed documents.
    public static let documents = 100
}

/// `POST /api/imaging`. Modality and day are required; empty texts are left out.
public struct ImagingExamCreate: Sendable, Equatable, Encodable {
    public let modality: String
    /// The picked day as `YYYY-MM-DD` with `records.date-only-input`, else
    /// `YYYY-MM-DDT00:00:00.000Z`, the day at UTC midnight
    /// (``ImagingExamWire/performedAt(forDay:dateOnly:)``).
    public let performedAt: String
    public let side: String?
    public let bodyPart: String?
    public let facility: String?
    public let requestingDoctor: String?
    public let conclusion: String?
    public let documentIds: [String]

    public init(
        modality: ImagingModality,
        day: String,
        side: ImagingSide?,
        bodyPart: String?,
        facility: String?,
        requestingDoctor: String?,
        conclusion: String?,
        documentIds: [String],
        dateOnly: Bool = DateOnlyInput.isOpen()
    ) {
        self.modality = modality.wire
        performedAt = ImagingExamWire.performedAt(forDay: day, dateOnly: dateOnly)
        self.side = side?.rawValue
        self.bodyPart = ImagingExamWire.cleaned(bodyPart)
        self.facility = ImagingExamWire.cleaned(facility)
        self.requestingDoctor = ImagingExamWire.cleaned(requestingDoctor)
        self.conclusion = ImagingExamWire.cleaned(conclusion)
        self.documentIds = documentIds
    }

    private enum CodingKeys: String, CodingKey {
        case modality, performedAt, side, bodyPart, facility, requestingDoctor, conclusion, documentIds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(modality, forKey: .modality)
        try c.encode(performedAt, forKey: .performedAt)
        try c.encodeIfPresent(side, forKey: .side)
        try c.encodeIfPresent(bodyPart, forKey: .bodyPart)
        try c.encodeIfPresent(facility, forKey: .facility)
        try c.encodeIfPresent(requestingDoctor, forKey: .requestingDoctor)
        try c.encodeIfPresent(conclusion, forKey: .conclusion)
        try c.encode(documentIds, forKey: .documentIds)
    }
}

/// `PATCH /api/imaging/{id}`: only what changed. A text emptied back to
/// nothing goes out as `null` (the server clears it); `documentIds`, when
/// present, replaces the filed documents (an empty list unlinks all).
public struct ImagingExamPatch: Sendable, Equatable, Encodable {
    public var modality: RecordPatchField<String> = .unchanged
    public var performedAt: RecordPatchField<String> = .unchanged
    public var side: RecordPatchField<String> = .unchanged
    public var bodyPart: RecordPatchField<String> = .unchanged
    public var facility: RecordPatchField<String> = .unchanged
    public var requestingDoctor: RecordPatchField<String> = .unchanged
    public var conclusion: RecordPatchField<String> = .unchanged
    public var documentIds: [String]?

    public init() {}

    /// The patch that takes `exam` to the edited values.
    public init(
        from exam: ImagingExam,
        modality: ImagingModality,
        day: String,
        side: ImagingSide?,
        bodyPart: String?,
        facility: String?,
        requestingDoctor: String?,
        conclusion: String?,
        documentIds: [String],
        dateOnly: Bool = DateOnlyInput.isOpen()
    ) {
        if modality != exam.modality { self.modality = .set(modality.wire) }
        if day != exam.dayKey { performedAt = .set(ImagingExamWire.performedAt(forDay: day, dateOnly: dateOnly)) }
        self.side = Self.field(new: side?.rawValue, old: exam.side?.rawValue)
        self.bodyPart = Self.field(new: ImagingExamWire.cleaned(bodyPart), old: exam.bodyPart)
        self.facility = Self.field(new: ImagingExamWire.cleaned(facility), old: exam.facility)
        self.requestingDoctor = Self.field(new: ImagingExamWire.cleaned(requestingDoctor), old: exam.requestingDoctor)
        self.conclusion = Self.field(new: ImagingExamWire.cleaned(conclusion), old: exam.conclusion)
        if documentIds != exam.documents.map(\.id) { self.documentIds = documentIds }
    }

    /// Nothing to send.
    public var isEmpty: Bool {
        modality == .unchanged && performedAt == .unchanged && side == .unchanged && bodyPart == .unchanged
            && facility == .unchanged && requestingDoctor == .unchanged && conclusion == .unchanged && documentIds == nil
    }

    private static func field(new: String?, old: String?) -> RecordPatchField<String> {
        if new == old { return .unchanged }
        guard let new else { return .clear }
        return .set(new)
    }

    private enum CodingKeys: String, CodingKey {
        case modality, performedAt, side, bodyPart, facility, requestingDoctor, conclusion, documentIds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try modality.encode(into: &c, forKey: .modality)
        try performedAt.encode(into: &c, forKey: .performedAt)
        try side.encode(into: &c, forKey: .side)
        try bodyPart.encode(into: &c, forKey: .bodyPart)
        try facility.encode(into: &c, forKey: .facility)
        try requestingDoctor.encode(into: &c, forKey: .requestingDoctor)
        try conclusion.encode(into: &c, forKey: .conclusion)
        try c.encodeIfPresent(documentIds, forKey: .documentIds)
    }
}

/// Wire helpers shared by the bodies.
public enum ImagingExamWire {
    /// The exam day at UTC midnight, as the web sends it.
    public static func instant(forDay day: String) -> String {
        "\(day)T00:00:00.000Z"
    }

    /// `performedAt` as it goes on the wire. A server that lists
    /// `records.date-only-input` (1.50.0) takes the day key itself, reads it
    /// in the owner's zone and stores 12:00 UTC; an older one gets the UTC
    /// midnight instant, as before.
    public static func performedAt(forDay day: String, dateOnly: Bool) -> String {
        dateOnly ? day : instant(forDay: day)
    }

    /// Trimmed; empty becomes `nil`.
    public static func cleaned(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// The `imaging` module (server 1.50.0): default-on, shown only on a server
/// that lists `records.imaging` in `/api/version` `features`. With the module
/// switched off, the page, its entry and the report leaf are gone; the data
/// routes keep answering.
public enum ImagingModule {
    public static let wireKey = ModuleKey.imaging.wireKey
    /// The report-selection leaf of the exams (history group).
    public static let reportLeaf = "IMAGING_EXAMS"

    public static func isAvailable(modules: [String: Bool]?, featureKeys: String?) -> Bool {
        ServerFeatureKeys.isOpen(.recordsImaging, in: featureKeys) && modules?[wireKey] != false
    }
}

/// Who may change an exam on another person's record: the `labs` section,
/// a new exam on WRITE, an edit or a delete on MANAGE. Without MANAGE the
/// exam opens read-only. The own record (no selected account) may do all.
public struct ImagingPermissions: Equatable, Sendable {
    public let canAdd: Bool
    public let canManage: Bool
    /// The vault can be listed to pick a file (READ on `documents`).
    public let canPickDocuments: Bool
    /// A file can be uploaded into the vault (the guardian of a managed
    /// profile on `documents`, ``DocumentRouteAccess``).
    public let canUploadDocuments: Bool

    public static let owner = ImagingPermissions(canAdd: true, canManage: true)

    public init(canAdd: Bool, canManage: Bool, canPickDocuments: Bool = true, canUploadDocuments: Bool = true) {
        self.canAdd = canAdd
        self.canManage = canManage
        self.canPickDocuments = canPickDocuments
        self.canUploadDocuments = canUploadDocuments
    }

    public init(active: AccountAccessEntry?) {
        guard let active else {
            self = .owner
            return
        }
        canAdd = active.allows(section: .labs, write: true)
        canManage = active.level == .manage && active.allows(section: .labs, write: true)
        canPickDocuments = active.allows(section: .documents, write: false)
        canUploadDocuments = active.allowsGuardian(section: .documents)
    }
}

/// The imaging routes as the record selector sees them (#203): reads and
/// a new exam ride the labs section, every edit and delete takes MANAGE.
public enum ImagingRoutePaths {
    public static let collection = "/api/imaging"

    public static func isImaging(_ path: String) -> Bool {
        path == collection || path.hasPrefix(collection + "/")
    }

    /// The routes a READ (GET) or WRITE (POST to the list) grant reaches.
    public static func isSectionLevel(_ path: String, method: HTTPMethod) -> Bool {
        method == .get || (method == .post && path == collection)
    }
}

/// The report leaves that ride a surface module of their own (the web's
/// `LEAF_MODULE`): with the module off the leaf is not offered. Only the
/// imaging exams need it in the app today. The leaf itself comes from the
/// server's vocabulary, so no feature key is asked here.
public enum ReportLeafModule {
    public static func isShown(_ leaf: String, modules: [String: Bool]?) -> Bool {
        guard leaf == ImagingModule.reportLeaf else { return true }
        return modules?[ImagingModule.wireKey] != false
    }
}
