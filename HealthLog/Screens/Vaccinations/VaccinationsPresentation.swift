import Foundation

/// The vaccine catalogue the server ships (`vaccine-catalog.ts`), by slug.
/// Names come from the web's `vaccinations.catalog.<slug>` wording. A slug
/// this build does not know is never offered, and a dose that carries one
/// reads with its own wording.
enum VaccineCatalog {
    static let slugs: [String] = [
        "tetanus", "diphtheria", "pertussis", "polio", "hepatitis-b", "covid-19",
        "influenza", "pneumococcal", "herpes-zoster", "rsv",
        "measles", "mumps", "rubella", "varicella", "hib", "rotavirus", "hpv", "tuberculosis",
        "fsme", "hepatitis-a", "meningococcal-acwy", "meningococcal-b", "rabies",
        "typhoid", "yellow-fever", "japanese-encephalitis", "cholera", "dengue",
        "td", "tdap", "tdap-ipv", "dtap-ipv", "hexavalent", "mmr", "mmrv", "hepa-hepb", "hepa-typhoid"
    ]

    static func isKnown(_ slug: String) -> Bool {
        slugs.contains(slug)
    }

    /// The catalogue keys by slug.
    private static let nameKeys: [String: String.LocalizationValue] = [
        "tetanus": "vaccinations.catalog.tetanus",
        "diphtheria": "vaccinations.catalog.diphtheria",
        "pertussis": "vaccinations.catalog.pertussis",
        "polio": "vaccinations.catalog.polio",
        "hepatitis-b": "vaccinations.catalog.hepatitis-b",
        "covid-19": "vaccinations.catalog.covid-19",
        "influenza": "vaccinations.catalog.influenza",
        "pneumococcal": "vaccinations.catalog.pneumococcal",
        "herpes-zoster": "vaccinations.catalog.herpes-zoster",
        "rsv": "vaccinations.catalog.rsv",
        "measles": "vaccinations.catalog.measles",
        "mumps": "vaccinations.catalog.mumps",
        "rubella": "vaccinations.catalog.rubella",
        "varicella": "vaccinations.catalog.varicella",
        "hib": "vaccinations.catalog.hib",
        "rotavirus": "vaccinations.catalog.rotavirus",
        "hpv": "vaccinations.catalog.hpv",
        "tuberculosis": "vaccinations.catalog.tuberculosis",
        "fsme": "vaccinations.catalog.fsme",
        "hepatitis-a": "vaccinations.catalog.hepatitis-a",
        "meningococcal-acwy": "vaccinations.catalog.meningococcal-acwy",
        "meningococcal-b": "vaccinations.catalog.meningococcal-b",
        "rabies": "vaccinations.catalog.rabies",
        "typhoid": "vaccinations.catalog.typhoid",
        "yellow-fever": "vaccinations.catalog.yellow-fever",
        "japanese-encephalitis": "vaccinations.catalog.japanese-encephalitis",
        "cholera": "vaccinations.catalog.cholera",
        "dengue": "vaccinations.catalog.dengue",
        "td": "vaccinations.catalog.td",
        "tdap": "vaccinations.catalog.tdap",
        "tdap-ipv": "vaccinations.catalog.tdap-ipv",
        "dtap-ipv": "vaccinations.catalog.dtap-ipv",
        "hexavalent": "vaccinations.catalog.hexavalent",
        "mmr": "vaccinations.catalog.mmr",
        "mmrv": "vaccinations.catalog.mmrv",
        "hepa-hepb": "vaccinations.catalog.hepa-hepb",
        "hepa-typhoid": "vaccinations.catalog.hepa-typhoid"
    ]

    /// The localized name of a known slug, `nil` for any other.
    static func name(_ slug: String) -> String? {
        nameKeys[slug].map { String(localized: $0) }
    }

    /// The single diseases an own vaccine can protect against, by name.
    static func antigensByName() -> [(slug: String, name: String)] {
        VaccineAntigen.slugs.compactMap { slug in name(slug).map { (slug, $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The picker's entries, by name in the app's language.
    static func sortedByName() -> [(slug: String, name: String)] {
        slugs.compactMap { slug in name(slug).map { (slug, $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// The words of the vaccination list and page, from the dose alone. Pure, so
/// rows and labels are pinned by tests.
enum VaccinationsPresentation {
    /// The symbol of the destination, as on the web (`Syringe`).
    static let symbol = "syringe"

    /// The vaccine, as the web names it: the catalogue's name, else the
    /// record's own vaccine, else the record's own wording, else "Impfung".
    static func title(_ dose: Vaccination) -> String {
        if let slug = dose.antigenSlug, let name = VaccineCatalog.name(slug) { return name }
        if let own = trimmed(dose.customVaccine?.name) { return own }
        if let words = trimmed(dose.vaccineName) { return words }
        return trimmed(dose.antigenSlug) ?? String(localized: "vaccinations.unnamed")
    }

    /// The record's own wording when the title is something else (a trade
    /// name under the catalogue entry).
    static func ownWording(_ dose: Vaccination) -> String? {
        guard let words = trimmed(dose.vaccineName), words != title(dose) else { return nil }
        return words
    }

    /// The day in the user's date style, on the day it states in every zone.
    static func day(_ dose: Vaccination, calendar: Calendar = .current, defaults: UserDefaults = .standard) -> String {
        HLDateFormat.calendarDate(dose.occurredAt, calendar: calendar, defaults: defaults)
    }

    /// Where the dose sits in its series, from the server's values only:
    /// "Auffrischung", "Dosis 2 von 3", "2. Dosis"; the recorded dose number
    /// when the server resolved none.
    static func seriesText(_ dose: Vaccination) -> String? {
        if let first = dose.series.first {
            if first.booster { return String(localized: "vaccinations.series.booster") }
            if let total = first.total { return String(localized: "vaccinations.series.ofTotal \(first.position) \(total)") }
            return String(localized: "vaccinations.series.doseN \(first.position)")
        }
        guard let number = dose.doseNumber else { return nil }
        if let total = dose.seriesDoses { return String(localized: "vaccinations.series.ofTotal \(number) \(total)") }
        return String(localized: "vaccinations.series.doseN \(number)")
    }

    /// The row's one meta line: the day and the place in the series.
    static func detail(_ dose: Vaccination, calendar: Calendar = .current, defaults: UserDefaults = .standard) -> String? {
        HLRowDetail.joined([day(dose, calendar: calendar, defaults: defaults), seriesText(dose)])
    }

    /// The batch expiry day, only when the server sent one.
    static func lotExpiry(_ dose: Vaccination, calendar: Calendar = .current, defaults: UserDefaults = .standard) -> String? {
        dose.lotExpiry.map { HLDateFormat.calendarDate($0, calendar: calendar, defaults: defaults) }
    }

    /// The planned booster day, a moment on the person's own calendar.
    static func boosterDay(_ renewal: VaccinationRenewal, calendar: Calendar = .current) -> String? {
        RelatedRecordFormat.date(renewal.dueAt, calendar: calendar)
    }

    /// An interval in words: "10 Jahre", "6 Monate"; full years as years.
    static func interval(months: Int, locale: Locale = .current) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        let years = months % 12 == 0
        formatter.allowedUnits = years ? [.year] : [.month]
        let parts = years ? DateComponents(year: months / 12) : DateComponents(month: months)
        return formatter.string(from: parts) ?? String(months)
    }

    /// The reminder's own name: "Tetanus Auffrischung".
    static func boosterLabel(_ dose: Vaccination) -> String {
        String(localized: "vaccinations.booster.label \(title(dose))")
    }

    /// What an own vaccine protects against, by the catalogue's names.
    static func protects(_ vaccine: Vaccination.CustomVaccineRef) -> String? {
        let names = vaccine.components.compactMap(VaccineCatalog.name)
        return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }

    /// The filed documents a reader may see; one the grant does not reach
    /// stays out, as on the web.
    static func files(_ documents: [ImagingExamDocument]?) -> [ImagingLinkedFile] {
        (documents ?? []).filter(\.isVisible).map(ImagingLinkedFile.init)
    }

    /// The doses by the year of their day, in the order given (newest first).
    static func yearGroups(_ doses: [Vaccination]) -> [VaccinationYearGroup] {
        var groups: [VaccinationYearGroup] = []
        for dose in doses {
            let year = dose.dayKey.map { String($0.prefix(4)) } ?? VaccinationYearGroup.undated
            if let index = groups.firstIndex(where: { $0.year == year }) {
                groups[index].doses.append(dose)
            } else {
                groups.append(VaccinationYearGroup(year: year, doses: [dose]))
            }
        }
        return groups.sorted { lhs, rhs in
            if lhs.year == VaccinationYearGroup.undated { return false }
            if rhs.year == VaccinationYearGroup.undated { return true }
            return lhs.year > rhs.year
        }
    }

    /// The earliest day the server takes (from 1900) up to today: a dose is
    /// recorded after the fact.
    static func pickerRange(calendar: Calendar = .current, now: Date = .now) -> ClosedRange<Date> {
        let earliest = calendar.date(from: DateComponents(year: 1900, month: 1, day: 1, hour: 12)) ?? .distantPast
        return earliest ... max(earliest, now)
    }

    /// A printed expiry may lie years ahead, or long past on an old card.
    static func expiryRange(calendar: Calendar = .current, now: Date = .now) -> ClosedRange<Date> {
        let earliest = calendar.date(from: DateComponents(year: 1900, month: 1, day: 1, hour: 12)) ?? .distantPast
        let latest = calendar.date(byAdding: .year, value: 20, to: now) ?? now
        return earliest ... latest
    }

    static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// How a practitioner reads in the form's picker and on the dose page,
    /// as on the web: the doctor's name, with the practice as a quieter
    /// second line when both are kept; without a name only the practice.
    /// Two doctors of one practice so stay apart (HealthLog#2057).
    static func practitionerLines(name: String?, practice: String?) -> (title: String, detail: String?)? {
        let name = trimmed(name)
        let practice = trimmed(practice)
        guard let title = name ?? practice else { return nil }
        let detail = name == nil || practice == name ? nil : practice
        return (title, detail)
    }
}

/// One year of doses in the list.
struct VaccinationYearGroup: Identifiable, Equatable {
    /// The id of the group of doses whose day cannot be read.
    static let undated = ""

    let year: String
    var doses: [Vaccination]

    var id: String {
        year
    }

    var title: String {
        year == Self.undated ? String(localized: "vaccinations.title") : year
    }
}
