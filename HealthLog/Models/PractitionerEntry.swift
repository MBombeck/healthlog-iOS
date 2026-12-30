import Foundation

/// One entry of the record's own address book (`/api/practitioners`): a
/// doctor or a practice, chosen on visits, vaccinations and treatment series.
public struct PractitionerEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let specialty: String?
    public let practice: String?
    public let location: String?
    public let phone: String?
    public let note: String?

    public init(
        id: String,
        name: String?,
        specialty: String? = nil,
        practice: String? = nil,
        location: String? = nil,
        phone: String? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.name = name
        self.specialty = specialty
        self.practice = practice
        self.location = location
        self.phone = phone
        self.note = note
    }

    private enum CodingKeys: String, CodingKey { case id, name, specialty, practice, location, phone, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        specialty = try? c.decodeIfPresent(String.self, forKey: .specialty)
        practice = try? c.decodeIfPresent(String.self, forKey: .practice)
        location = try? c.decodeIfPresent(String.self, forKey: .location)
        phone = try? c.decodeIfPresent(String.self, forKey: .phone)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
    }

    /// The short form the series and vaccination forms know.
    var reference: SeriesPractitioner {
        SeriesPractitioner(id: id, name: name, specialty: specialty, practice: practice)
    }
}

extension PractitionerEntry {
    /// The choice once `id` has left the address book. The record that already
    /// names the entry keeps it: sent unchanged, the server leaves the name
    /// where it is, and clearing it here would take it off. Anywhere else the
    /// entry can no longer be filed.
    static func choice(_ chosen: String?, afterDeleting id: String, original: String?) -> String? {
        chosen == id && original != id ? nil : chosen
    }
}

/// `data` of `GET /api/practitioners`; one unreadable entry drops alone.
struct PractitionerEntryPage: Decodable, Sendable {
    let entries: [PractitionerEntry]
    /// The rows the server sent, the unreadable ones too: the next page starts
    /// behind them.
    let rowCount: Int

    init(from decoder: Decoder) throws {
        let rows = try decoder.singleValueContainer().decode([Lenient<PractitionerEntry>].self)
        entries = rows.compactMap(\.value)
        rowCount = rows.count
    }
}

/// `POST /api/practitioners` and `PATCH /api/practitioners/{id}`: a create
/// names what is filled, an edit what changed (`null` clears).
public struct PractitionerWrite: Encodable, Sendable, Equatable {
    public var name: RecordPatchField<String> = .unchanged
    public var specialty: RecordPatchField<String> = .unchanged
    public var practice: RecordPatchField<String> = .unchanged
    public var location: RecordPatchField<String> = .unchanged
    public var phone: RecordPatchField<String> = .unchanged
    public var note: RecordPatchField<String> = .unchanged

    public init() {}

    public var isEmpty: Bool {
        self == PractitionerWrite()
    }

    private enum CodingKeys: String, CodingKey { case name, specialty, practice, location, phone, note }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try name.encode(into: &c, forKey: .name)
        try specialty.encode(into: &c, forKey: .specialty)
        try practice.encode(into: &c, forKey: .practice)
        try location.encode(into: &c, forKey: .location)
        try phone.encode(into: &c, forKey: .phone)
        try note.encode(into: &c, forKey: .note)
    }
}

/// `GET /api/practitioners/suggestions` (server 1.51,
/// `practitioners.suggestions`): what the address book already holds, newest
/// first.
public struct PractitionerSuggestions: Decodable, Sendable, Equatable {
    public struct Practice: Decodable, Sendable, Equatable, Hashable {
        public let practice: String
        public let location: String?
        public let phone: String?

        public init(practice: String, location: String? = nil, phone: String? = nil) {
            self.practice = practice
            self.location = location
            self.phone = phone
        }
    }

    public let practices: [Practice]
    public let specialties: [String]

    public static let none = PractitionerSuggestions(practices: [], specialties: [])

    init(practices: [Practice], specialties: [String]) {
        self.practices = practices
        self.specialties = specialties
    }

    private enum CodingKeys: String, CodingKey { case practices, specialties }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        practices = ((try? c.decode([Lenient<Practice>].self, forKey: .practices)) ?? []).compactMap(\.value)
        specialties = (try? c.decode([String].self, forKey: .specialties)) ?? []
    }
}

/// What the address book form edits: one draft for adding and editing. A name
/// or a practice is enough, as on the web.
struct PractitionerDraft: Equatable {
    var name = ""
    var specialty = ""
    var practice = ""
    var location = ""
    var phone = ""
    var note = ""

    enum Limit {
        static let name = 160
        static let specialty = 120
        static let practice = 160
        static let location = 300
        static let phone = 60
        static let note = 2000
    }

    init(entry: PractitionerEntry? = nil) {
        guard let entry else { return }
        name = entry.name ?? ""
        specialty = entry.specialty ?? ""
        practice = entry.practice ?? ""
        location = entry.location ?? ""
        phone = entry.phone ?? ""
        note = entry.note ?? ""
    }

    var canSave: Bool {
        Self.cleaned(name) != nil || Self.cleaned(practice) != nil
    }

    /// Without a person's name the practice becomes the name and is not
    /// repeated beside it, as on the web.
    private var resolved: (name: String?, practice: String?) {
        if let own = Self.cleaned(name) { return (own, Self.cleaned(practice)) }
        return (Self.cleaned(practice), nil)
    }

    /// The practice as typed or picked: a known one fills its address and
    /// phone into the fields still empty.
    mutating func setPractice(_ value: String, known: [PractitionerSuggestions.Practice]) {
        practice = value
        guard let key = Self.cleaned(value),
              let match = known.first(where: { $0.practice.caseInsensitiveCompare(key) == .orderedSame }) else { return }
        if Self.cleaned(location) == nil { location = match.location ?? location }
        if Self.cleaned(phone) == nil { phone = match.phone ?? phone }
    }

    func createBody() -> PractitionerWrite? {
        guard canSave else { return nil }
        return patch(from: PractitionerDraft())
    }

    func patch(from original: PractitionerDraft) -> PractitionerWrite {
        var body = PractitionerWrite()
        body.name = VisitPatch.field(resolved.name, Self.cleaned(original.name))
        body.practice = VisitPatch.field(resolved.practice, Self.cleaned(original.practice))
        body.specialty = VisitPatch.field(Self.cleaned(specialty), Self.cleaned(original.specialty))
        body.location = VisitPatch.field(Self.cleaned(location), Self.cleaned(original.location))
        body.phone = VisitPatch.field(Self.cleaned(phone), Self.cleaned(original.phone))
        body.note = VisitPatch.field(Self.cleaned(note), Self.cleaned(original.note))
        return body
    }

    /// Trimmed; empty becomes `nil`.
    static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
