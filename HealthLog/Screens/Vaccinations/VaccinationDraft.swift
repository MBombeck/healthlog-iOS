import Foundation

/// What the vaccination sheet edits: one draft for adding and editing. The
/// day and a vaccine (a catalogue pick, an own vaccine or the record's own
/// words) are required, as on the server; everything else may stay empty.
struct VaccinationDraft: Equatable {
    /// The vaccine picked from a list.
    enum Choice: Hashable {
        case none
        case catalog(String)
        case custom(String)
    }

    var choice: Choice
    /// The record's own wording ("Freitext"), verbatim.
    var vaccineName: String
    /// Noon of the picked day in the device zone (``CalendarDate``).
    var day: Date
    var doseNumber: Int?
    var seriesDoses: Int?
    var lotNumber: String
    /// Noon of the batch's expiry day, `nil` when not given.
    var lotExpiry: Date?
    var site: VaccinationSite?
    var practitionerId: String?
    var note: String
    /// Vault documents filed against the dose, in link order.
    private(set) var documentIds: [String] = []

    init(dose: Vaccination?, calendar: Calendar = .current, now: Date = .now) {
        if let slug = dose?.antigenSlug {
            choice = .catalog(slug)
        } else if let own = dose?.customVaccineId {
            choice = .custom(own)
        } else {
            choice = .none
        }
        vaccineName = dose?.vaccineName ?? ""
        day = dose?.localDay(calendar: calendar)
            ?? CalendarDate.localDay(CalendarDate.key(forPicked: now, calendar: calendar), calendar: calendar) ?? now
        doseNumber = dose?.doseNumber
        seriesDoses = dose?.seriesDoses
        lotNumber = dose?.lotNumber ?? ""
        lotExpiry = dose?.lotExpiry.flatMap { CalendarDate.localDay($0, calendar: calendar) }
        site = dose?.site
        practitionerId = dose?.practitioner?.id
        note = dose?.note ?? ""
    }

    /// The server's bound on filed documents (`documentIds`).
    static let documentLimit = 100

    /// Takes over the dose's documents once they are read.
    mutating func adoptDocuments(_ ids: [String]) {
        documentIds = ids
    }

    mutating func link(_ id: String) {
        guard !documentIds.contains(id), documentIds.count < Self.documentLimit else { return }
        documentIds.append(id)
    }

    mutating func unlink(_ id: String) {
        documentIds.removeAll { $0 == id }
    }

    /// A vaccine is named: picked from a list or typed.
    var canSave: Bool {
        choice != .none || Self.cleaned(vaccineName) != nil
    }

    func dayKey(calendar: Calendar = .current) -> String {
        CalendarDate.key(forPicked: day, calendar: calendar)
    }

    var slug: String? {
        if case let .catalog(slug) = choice { return slug }
        return nil
    }

    var customId: String? {
        if case let .custom(id) = choice { return id }
        return nil
    }

    /// `dateOnly`: the server lists `records.date-only-input` and takes the
    /// day key; an older one gets the day at UTC midnight, which it reads as
    /// that day. `expiryKey`: the server takes the batch expiry under it.
    func createBody(
        expiryKey: String?,
        calendar: Calendar = .current,
        dateOnly: Bool = DateOnlyInput.isOpen()
    ) -> VaccinationCreate? {
        guard canSave else { return nil }
        var body = VaccinationCreate(occurredAt: ImagingExamWire.performedAt(forDay: dayKey(calendar: calendar), dateOnly: dateOnly))
        body.antigenSlug = slug
        body.customVaccineId = customId
        body.vaccineName = Self.cleaned(vaccineName)
        body.doseNumber = doseNumber
        body.seriesDoses = seriesDoses
        body.lotNumber = Self.cleaned(lotNumber)
        body.site = site
        body.practitionerId = practitionerId
        body.note = Self.cleaned(note)
        body.documentIds = documentIds.isEmpty ? nil : documentIds
        if let expiryKey, let lotExpiry {
            body.lotExpiry = (expiryKey, CalendarDate.key(forPicked: lotExpiry, calendar: calendar))
        }
        return body
    }

    /// What changed against `dose`; `nil` when the draft cannot be saved.
    /// `documents`: the ids filed so far, `nil` while they are not known;
    /// then the links are left alone, whatever the draft holds.
    func patch(
        for dose: Vaccination,
        expiryKey: String?,
        documents: [String]? = nil,
        calendar: Calendar = .current,
        dateOnly: Bool = DateOnlyInput.isOpen()
    ) -> VaccinationPatch? {
        guard canSave else { return nil }
        let original = VaccinationDraft(dose: dose, calendar: calendar)
        var patch = VaccinationPatch()
        let key = dayKey(calendar: calendar)
        if key != dose.dayKey { patch.occurredAt = .set(ImagingExamWire.performedAt(forDay: key, dateOnly: dateOnly)) }
        if choice != original.choice {
            patch.antigenSlug = VaccinationPatch.field(slug, original.slug)
            patch.customVaccineId = VaccinationPatch.field(customId, original.customId)
        }
        patch.vaccineName = VaccinationPatch.field(Self.cleaned(vaccineName), Self.cleaned(original.vaccineName))
        patch.doseNumber = VaccinationPatch.field(doseNumber, original.doseNumber)
        patch.seriesDoses = VaccinationPatch.field(seriesDoses, original.seriesDoses)
        patch.lotNumber = VaccinationPatch.field(Self.cleaned(lotNumber), Self.cleaned(original.lotNumber))
        patch.site = VaccinationPatch.field(site?.rawValue, original.site?.rawValue)
        patch.practitionerId = VaccinationPatch.field(practitionerId, original.practitionerId)
        patch.note = VaccinationPatch.field(Self.cleaned(note), Self.cleaned(original.note))
        if let documents, documents != documentIds { patch.documentIds = documentIds }
        if let expiryKey {
            patch.lotExpiryKey = expiryKey
            patch.lotExpiry = VaccinationPatch.field(
                lotExpiry.map { CalendarDate.key(forPicked: $0, calendar: calendar) },
                original.lotExpiry.map { CalendarDate.key(forPicked: $0, calendar: calendar) }
            )
            if patch.lotExpiry == .unchanged { patch.lotExpiryKey = nil }
        }
        return patch
    }

    /// The dose as the list shows it until the server answers: the draft over
    /// `dose` (or a new dose under `id`). The series is the server's to
    /// derive; an edit keeps the old one meanwhile, a new dose shows the
    /// typed number.
    func preview(
        of dose: Vaccination?,
        id: String,
        customVaccines: [Vaccination.CustomVaccineRef],
        practitioners: [SeriesPractitioner],
        expiryKey: String?,
        calendar: Calendar = .current
    ) -> Vaccination {
        let own = customId.flatMap { id in
            customVaccines.first { $0.id == id } ?? (dose?.customVaccine?.id == id ? dose?.customVaccine : nil)
        }
        let person: Vaccination.Practitioner? = practitionerId.flatMap { id in
            if let entry = practitioners.first(where: { $0.id == id }) {
                return Vaccination.Practitioner(id: id, name: entry.name, specialty: entry.specialty, practice: entry.practice)
            }
            return dose?.practitioner?.id == id ? dose?.practitioner : nil
        }
        let unchangedSeries = dose.map { $0.doseNumber == doseNumber && $0.antigenSlug == slug } ?? false
        return Vaccination(
            id: id,
            occurredAt: dayKey(calendar: calendar),
            antigenSlug: slug,
            vaccineName: Self.cleaned(vaccineName),
            doseNumber: doseNumber,
            seriesDoses: seriesDoses,
            lotNumber: Self.cleaned(lotNumber),
            site: site,
            catalogSlug: slug,
            customVaccine: own,
            customVaccineId: customId,
            series: unchangedSeries ? dose?.series ?? [] : [],
            practitioner: person,
            note: Self.cleaned(note),
            lotExpiry: lotExpiry.map { CalendarDate.key(forPicked: $0, calendar: calendar) },
            lotExpiryKey: expiryKey ?? dose?.lotExpiryKey
        )
    }

    /// Trimmed; empty becomes `nil`.
    static func cleaned(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Caps a text at the server's bound while typing.
    static func capped(_ text: String, at limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) : text
    }
}
