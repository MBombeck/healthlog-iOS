import Foundation

/// **Vaccinations (HealthLog#2057)** — `GET /api/vaccinations` as the list
/// reads it: the record's live doses, newest first, each with its series
/// already resolved by the server.
///
/// Only `id` and `occurredAt` are required to keep a row; every other field
/// is optional, so a key-rotation gap (`note: null`), a slug this build does
/// not know or a newer server with more keys never fails the list. A row the
/// app cannot read is left out on its own. `Codable`, because the answer is
/// kept in the SWR cache.
public struct VaccinationList: Codable, Sendable, Equatable {
    public let vaccinations: [Vaccination]
    /// The boosters already planned (server 1.39). `nil` when the server
    /// sent `null`: the grant does not reach the reminders. A server without
    /// the key reads as none planned.
    public let renewals: [VaccinationRenewal]?

    public init(vaccinations: [Vaccination] = [], renewals: [VaccinationRenewal]? = []) {
        self.vaccinations = vaccinations
        self.renewals = renewals
    }

    private enum CodingKeys: String, CodingKey { case vaccinations, renewals }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vaccinations, forKey: .vaccinations)
        // `null` stays apart from "none planned" in the cache.
        try c.encode(renewals, forKey: .renewals)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vaccinations = ((try? c.decodeIfPresent([Lenient<Vaccination>].self, forKey: .vaccinations)) ?? [])
            .compactMap(\.value)
        renewals = c.contains(.renewals)
            ? (try? c.decodeIfPresent([Lenient<VaccinationRenewal>].self, forKey: .renewals))?.compactMap(\.value)
            : []
    }
}

/// Where a dose was given (`VaccinationSite`). A word this build does not
/// know reads as no site and is never sent back changed.
public enum VaccinationSite: String, CaseIterable, Codable, Sendable, Identifiable {
    case leftArm = "LEFT_ARM"
    case rightArm = "RIGHT_ARM"
    case leftThigh = "LEFT_THIGH"
    case rightThigh = "RIGHT_THIGH"
    case oral = "ORAL"
    case nasal = "NASAL"
    case other = "OTHER"

    public var id: String {
        rawValue
    }

    /// The web's `vaccinations.site.*` wording.
    public var label: String {
        switch self {
        case .leftArm: String(localized: "vaccinations.site.LEFT_ARM")
        case .rightArm: String(localized: "vaccinations.site.RIGHT_ARM")
        case .leftThigh: String(localized: "vaccinations.site.LEFT_THIGH")
        case .rightThigh: String(localized: "vaccinations.site.RIGHT_THIGH")
        case .oral: String(localized: "vaccinations.site.ORAL")
        case .nasal: String(localized: "vaccinations.site.NASAL")
        case .other: String(localized: "vaccinations.site.OTHER")
        }
    }
}

/// One administered dose (`Vaccination`). `occurredAt` is a date-only value
/// (``CalendarDate``): read as the day it states, never in the device zone.
public struct Vaccination: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let occurredAt: String
    /// A catalogue slug (`influenza`, `tdap`, ...); may be one this build or
    /// even this server does not know.
    public let antigenSlug: String?
    /// The record's own wording, verbatim (may be a trade name).
    public let vaccineName: String?
    public let doseNumber: Int?
    public let seriesDoses: Int?
    public let lotNumber: String?
    public let site: VaccinationSite?
    /// `catalogEntry.slug`: the server resolved the slug; `nil` when it did not.
    public let catalogSlug: String?
    public let customVaccine: CustomVaccineRef?
    public let customVaccineId: String?
    public let series: [SeriesPosition]
    public let practitioner: Practitioner?
    public let note: String?
    /// The batch's expiry date (server 1.51, HealthLog#2056), a date-only
    /// value; `nil` when unset or on a server without the field.
    public let lotExpiry: String?
    /// The key the server carried the expiry under, `nil` when the answer
    /// had none (a server before 1.51). Writes use the same key
    /// (``VaccinationLotExpiry``), so the app never sends a key the server
    /// did not show.
    public let lotExpiryKey: String?

    /// Where this dose sits in one antigen's series, as the server derived it.
    public struct SeriesPosition: Codable, Sendable, Equatable, Hashable {
        public let antigen: String?
        public let position: Int
        public let total: Int?
        public let booster: Bool

        public init(antigen: String? = nil, position: Int, total: Int? = nil, booster: Bool = false) {
            self.antigen = antigen
            self.position = position
            self.total = total
            self.booster = booster
        }

        private enum CodingKeys: String, CodingKey { case antigen, position, total, booster }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            antigen = try? c.decodeIfPresent(String.self, forKey: .antigen)
            position = try c.decode(Int.self, forKey: .position)
            total = try? c.decodeIfPresent(Int.self, forKey: .total)
            booster = (try? c.decodeIfPresent(Bool.self, forKey: .booster)) ?? false
        }
    }

    /// The practice that gave the dose, resolved from the address book.
    public struct Practitioner: Codable, Sendable, Equatable, Hashable {
        public let id: String
        public let name: String?
        public let specialty: String?
        public let practice: String?

        public init(id: String, name: String?, specialty: String? = nil, practice: String? = nil) {
            self.id = id
            self.name = name
            self.specialty = specialty
            self.practice = practice
        }

        private enum CodingKeys: String, CodingKey { case id, name, specialty, practice }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            specialty = try? c.decodeIfPresent(String.self, forKey: .specialty)
            practice = try? c.decodeIfPresent(String.self, forKey: .practice)
        }

        /// The name, else the practice, as the address book holds them; the
        /// same order as ``SeriesPractitioner/displayName`` and the web.
        public var displayName: String? {
            [name, practice]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
    }

    /// One of the record's own vaccine definitions (server 1.42).
    public struct CustomVaccineRef: Codable, Sendable, Equatable, Hashable, Identifiable {
        public let id: String
        public let name: String
        /// The antigens it protects against, in the catalogue's order.
        public let components: [String]
        public let typicalSeriesDoses: Int?
        public let boosterIntervalMonths: Int?

        public init(
            id: String,
            name: String,
            components: [String] = [],
            typicalSeriesDoses: Int? = nil,
            boosterIntervalMonths: Int? = nil
        ) {
            self.id = id
            self.name = name
            self.components = components
            self.typicalSeriesDoses = typicalSeriesDoses
            self.boosterIntervalMonths = boosterIntervalMonths
        }

        private enum CodingKeys: String, CodingKey { case id, name, components, typicalSeriesDoses, boosterIntervalMonths }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            components = (try? c.decodeIfPresent([String].self, forKey: .components)) ?? []
            typicalSeriesDoses = try? c.decodeIfPresent(Int.self, forKey: .typicalSeriesDoses)
            boosterIntervalMonths = try? c.decodeIfPresent(Int.self, forKey: .boosterIntervalMonths)
        }
    }

    public init(
        id: String,
        occurredAt: String,
        antigenSlug: String? = nil,
        vaccineName: String? = nil,
        doseNumber: Int? = nil,
        seriesDoses: Int? = nil,
        lotNumber: String? = nil,
        site: VaccinationSite? = nil,
        catalogSlug: String? = nil,
        customVaccine: CustomVaccineRef? = nil,
        customVaccineId: String? = nil,
        series: [SeriesPosition] = [],
        practitioner: Practitioner? = nil,
        note: String? = nil,
        lotExpiry: String? = nil,
        lotExpiryKey: String? = nil
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.antigenSlug = antigenSlug
        self.vaccineName = vaccineName
        self.doseNumber = doseNumber
        self.seriesDoses = seriesDoses
        self.lotNumber = lotNumber
        self.site = site
        self.catalogSlug = catalogSlug
        self.customVaccine = customVaccine
        self.customVaccineId = customVaccineId ?? customVaccine?.id
        self.series = series
        self.practitioner = practitioner
        self.note = note
        self.lotExpiry = lotExpiry
        self.lotExpiryKey = lotExpiryKey ?? (lotExpiry == nil ? nil : VaccinationLotExpiry.defaultKey)
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? {
            nil
        }

        init(_ string: String) {
            stringValue = string
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    private struct CatalogEntry: Codable {
        let slug: String
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func text(_ name: String) -> String? {
            guard let raw = try? c.decodeIfPresent(String.self, forKey: Key(name)) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : raw
        }
        func int(_ name: String) -> Int? {
            try? c.decodeIfPresent(Int.self, forKey: Key(name))
        }
        id = try c.decode(String.self, forKey: Key("id"))
        occurredAt = try c.decode(String.self, forKey: Key("occurredAt"))
        antigenSlug = text("antigenSlug")
        vaccineName = text("vaccineName")
        doseNumber = int("doseNumber")
        seriesDoses = int("seriesDoses")
        lotNumber = text("lotNumber")
        site = text("site").flatMap(VaccinationSite.init(rawValue:))
        catalogSlug = (try? c.decodeIfPresent(CatalogEntry.self, forKey: Key("catalogEntry")))?.slug
        customVaccine = try? c.decodeIfPresent(CustomVaccineRef.self, forKey: Key("customVaccine"))
        customVaccineId = text("customVaccineId") ?? customVaccine?.id
        series = ((try? c.decodeIfPresent([Lenient<SeriesPosition>].self, forKey: Key("series"))) ?? []).compactMap(\.value)
        practitioner = try? c.decodeIfPresent(Practitioner.self, forKey: Key("practitioner"))
        note = text("note")
        // The key's presence (even as `null`) is the proof that the server
        // knows the field.
        let expiryKey = VaccinationLotExpiry.candidateKeys.first { c.contains(Key($0)) }
        lotExpiryKey = expiryKey
        lotExpiry = expiryKey.flatMap { text($0) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: Key("id"))
        try c.encode(occurredAt, forKey: Key("occurredAt"))
        try c.encodeIfPresent(antigenSlug, forKey: Key("antigenSlug"))
        try c.encodeIfPresent(vaccineName, forKey: Key("vaccineName"))
        try c.encodeIfPresent(doseNumber, forKey: Key("doseNumber"))
        try c.encodeIfPresent(seriesDoses, forKey: Key("seriesDoses"))
        try c.encodeIfPresent(lotNumber, forKey: Key("lotNumber"))
        try c.encodeIfPresent(site, forKey: Key("site"))
        try c.encodeIfPresent(catalogSlug.map(CatalogEntry.init(slug:)), forKey: Key("catalogEntry"))
        try c.encodeIfPresent(customVaccine, forKey: Key("customVaccine"))
        try c.encodeIfPresent(customVaccineId, forKey: Key("customVaccineId"))
        try c.encode(series, forKey: Key("series"))
        try c.encodeIfPresent(practitioner, forKey: Key("practitioner"))
        try c.encodeIfPresent(note, forKey: Key("note"))
        if let lotExpiryKey {
            if let lotExpiry {
                try c.encode(lotExpiry, forKey: Key(lotExpiryKey))
            } else {
                try c.encodeNil(forKey: Key(lotExpiryKey))
            }
        }
    }

    /// The dose day as `YYYY-MM-DD` (its UTC date), `nil` when unreadable.
    public var dayKey: String? {
        CalendarDate.components(occurredAt).map { parts in
            String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
    }

    /// Noon of the dose day in `calendar`'s zone, for pickers and formatters.
    public func localDay(calendar: Calendar = .current) -> Date? {
        CalendarDate.localDay(occurredAt, calendar: calendar)
    }
}

/// The batch expiry (`lotExpiresOn`, server 1.51, HealthLog#2056 and
/// #2059): `YYYY-MM-DD` or `null` on every dose, taken strictly as
/// `YYYY-MM-DD` by POST and PATCH (`null` clears it).
///
/// Shown only when the server sends a value. The sheet offers the field when
/// the server knows it: a dose in the last answer carried the key (the
/// server lists every field of a dose, `null` included) or, with no dose to
/// tell, the server is 1.51 or newer. On an older server the key never goes
/// out.
public enum VaccinationLotExpiry {
    /// The wire name of the field.
    public static let defaultKey = "lotExpiresOn"
    /// The names the decoder looks under.
    public static let candidateKeys = [defaultKey]
    public static let minimumServerVersion = "1.51.0"

    /// The key to write under, or `nil` when the server does not take the field.
    public static func writeKey(observed: [Vaccination], serverVersion: String?) -> String? {
        if let key = observed.lazy.compactMap(\.lotExpiryKey).first { return key }
        // A server that answered doses without the key has no such field.
        if !observed.isEmpty { return nil }
        guard let serverVersion else { return nil }
        return ServerVersionInfo(version: serverVersion).isAtLeast(minimumServerVersion) ? defaultKey : nil
    }
}

/// `GET /api/vaccinations/custom` (server 1.42): the record's own vaccines.
struct CustomVaccineList: Decodable, Sendable {
    let vaccines: [Vaccination.CustomVaccineRef]

    init(from decoder: Decoder) throws {
        let rows = (try? decoder.singleValueContainer().decode([Lenient<Vaccination.CustomVaccineRef>].self)) ?? []
        vaccines = rows.compactMap(\.value)
    }
}

/// The server's bounds (`vaccinationCreateSchema`), so the form refuses what
/// the server would.
public enum VaccinationLimit {
    public static let vaccineName = 200
    public static let lotNumber = 64
    public static let note = 2000
    public static let doseNumber = 1 ... 20
    public static let seriesDoses = 1 ... 10
}

/// `POST /api/vaccinations`. The day and one identity arm are required;
/// empty fields are left out.
public struct VaccinationCreate: Sendable, Equatable, Encodable {
    public var occurredAt: String
    public var antigenSlug: String?
    public var customVaccineId: String?
    public var vaccineName: String?
    public var doseNumber: Int?
    public var seriesDoses: Int?
    public var lotNumber: String?
    public var site: VaccinationSite?
    public var practitionerId: String?
    public var note: String?
    /// Vault documents to file against the dose.
    public var documentIds: [String]?
    /// The expiry under the key the server showed (``VaccinationLotExpiry``).
    public var lotExpiry: (key: String, day: String)?

    public init(occurredAt: String) {
        self.occurredAt = occurredAt
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.occurredAt == rhs.occurredAt && lhs.antigenSlug == rhs.antigenSlug && lhs.customVaccineId == rhs.customVaccineId
            && lhs.vaccineName == rhs.vaccineName && lhs.doseNumber == rhs.doseNumber && lhs.seriesDoses == rhs.seriesDoses
            && lhs.lotNumber == rhs.lotNumber && lhs.site == rhs.site && lhs.practitionerId == rhs.practitionerId
            && lhs.note == rhs.note && lhs.documentIds == rhs.documentIds && lhs.lotExpiry?.key == rhs.lotExpiry?.key && lhs.lotExpiry?
            .day == rhs.lotExpiry?.day
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? {
            nil
        }

        init(_ string: String) {
            stringValue = string
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(occurredAt, forKey: Key("occurredAt"))
        try c.encodeIfPresent(antigenSlug, forKey: Key("antigenSlug"))
        try c.encodeIfPresent(customVaccineId, forKey: Key("customVaccineId"))
        try c.encodeIfPresent(vaccineName, forKey: Key("vaccineName"))
        try c.encodeIfPresent(doseNumber, forKey: Key("doseNumber"))
        try c.encodeIfPresent(seriesDoses, forKey: Key("seriesDoses"))
        try c.encodeIfPresent(lotNumber, forKey: Key("lotNumber"))
        try c.encodeIfPresent(site, forKey: Key("site"))
        try c.encodeIfPresent(practitionerId, forKey: Key("practitionerId"))
        try c.encodeIfPresent(note, forKey: Key("note"))
        try c.encodeIfPresent(documentIds, forKey: Key("documentIds"))
        if let lotExpiry { try c.encode(lotExpiry.day, forKey: Key(lotExpiry.key)) }
    }
}

/// `PATCH /api/vaccinations/{id}`: only what changed; `null` clears a field.
public struct VaccinationPatch: Sendable, Equatable, Encodable {
    public var occurredAt: RecordPatchField<String> = .unchanged
    public var antigenSlug: RecordPatchField<String> = .unchanged
    public var customVaccineId: RecordPatchField<String> = .unchanged
    public var vaccineName: RecordPatchField<String> = .unchanged
    public var doseNumber: RecordPatchField<Int> = .unchanged
    public var seriesDoses: RecordPatchField<Int> = .unchanged
    public var lotNumber: RecordPatchField<String> = .unchanged
    public var site: RecordPatchField<String> = .unchanged
    public var practitionerId: RecordPatchField<String> = .unchanged
    public var note: RecordPatchField<String> = .unchanged
    /// The whole new list of filed documents; `nil` leaves the links alone.
    public var documentIds: [String]?
    /// The key the server showed for the expiry, and the change under it.
    public var lotExpiryKey: String?
    public var lotExpiry: RecordPatchField<String> = .unchanged

    public init() {}

    /// Nothing to send.
    public var isEmpty: Bool {
        self == VaccinationPatch()
    }

    /// The field change from `old` to `new`.
    static func field<V: Equatable>(_ new: V?, _ old: V?) -> RecordPatchField<V> {
        if new == old { return .unchanged }
        guard let new else { return .clear }
        return .set(new)
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? {
            nil
        }

        init(_ string: String) {
            stringValue = string
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try occurredAt.encode(into: &c, forKey: Key("occurredAt"))
        try antigenSlug.encode(into: &c, forKey: Key("antigenSlug"))
        try customVaccineId.encode(into: &c, forKey: Key("customVaccineId"))
        try vaccineName.encode(into: &c, forKey: Key("vaccineName"))
        try doseNumber.encode(into: &c, forKey: Key("doseNumber"))
        try seriesDoses.encode(into: &c, forKey: Key("seriesDoses"))
        try lotNumber.encode(into: &c, forKey: Key("lotNumber"))
        try site.encode(into: &c, forKey: Key("site"))
        try practitionerId.encode(into: &c, forKey: Key("practitionerId"))
        try note.encode(into: &c, forKey: Key("note"))
        try c.encodeIfPresent(documentIds, forKey: Key("documentIds"))
        if let lotExpiryKey { try lotExpiry.encode(into: &c, forKey: Key(lotExpiryKey)) }
    }
}

/// What a reader of a shared record may do here: the vaccination routes ride
/// the profile section; a new dose needs WRITE, an edit and a delete MANAGE.
public struct VaccinationPermissions: Equatable, Sendable {
    public let canAdd: Bool
    public let canManage: Bool
    /// The vault can be listed to pick a file (READ on `documents`).
    public let canPickDocuments: Bool
    /// A file can be uploaded into the vault (``DocumentRouteAccess``).
    public let canUploadDocuments: Bool
    /// A booster is a reminder of the measurements section; the server
    /// refuses it for a grant that does not reach that section.
    public let canPlanBooster: Bool

    public static let owner = VaccinationPermissions(canAdd: true, canManage: true)

    public init(
        canAdd: Bool,
        canManage: Bool,
        canPickDocuments: Bool = true,
        canUploadDocuments: Bool = true,
        canPlanBooster: Bool = true
    ) {
        self.canAdd = canAdd
        self.canManage = canManage
        self.canPickDocuments = canPickDocuments
        self.canUploadDocuments = canUploadDocuments
        self.canPlanBooster = canPlanBooster
    }

    public init(active: AccountAccessEntry?) {
        guard let active else {
            self = .owner
            return
        }
        canAdd = active.allows(section: .profile, write: true)
        canManage = active.level == .manage && active.allows(section: .profile, write: true)
        canPickDocuments = active.allows(section: .documents, write: false)
        canUploadDocuments = active.allowsGuardian(section: .documents)
        canPlanBooster = canAdd && active.allows(section: .measurements, write: false)
    }
}
