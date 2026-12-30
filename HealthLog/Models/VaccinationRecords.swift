import Foundation

/// One antigen's planned booster (`renewals`, server 1.39): the date of the
/// reminder the person confirmed, never one the app works out.
public struct VaccinationRenewal: Codable, Sendable, Equatable, Hashable {
    public let antigen: String
    /// The day the reminder is due, an ISO instant.
    public let dueAt: String

    public init(antigen: String, dueAt: String) {
        self.antigen = antigen
        self.dueAt = dueAt
    }
}

/// One dose with the documents filed against it, as `GET` and `PATCH
/// /api/vaccinations/{id}` and the restore answer. `documents` is `nil` when
/// the answer has none of its own (the list and a new dose), which means "not
/// known", never "none".
public struct VaccinationDetail: Decodable, Sendable, Equatable {
    public let dose: Vaccination
    public let documents: [ImagingExamDocument]?

    private enum CodingKeys: String, CodingKey { case documents }

    public init(from decoder: Decoder) throws {
        dose = try Vaccination(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        documents = (try? c.decodeIfPresent([Lenient<ImagingExamDocument>].self, forKey: .documents))?.compactMap(\.value)
    }
}

/// `POST /api/vaccinations/{id}/booster`. The server reads the antigen from
/// the dose; the interval and the reminder's name are the person's.
public struct VaccinationBoosterPlan: Encodable, Sendable, Equatable {
    public static let labelLimit = 120
    public static let monthRange = 1 ... 600

    public let intervalMonths: Int
    public let label: String

    public init(intervalMonths: Int, label: String) {
        self.intervalMonths = min(max(intervalMonths, Self.monthRange.lowerBound), Self.monthRange.upperBound)
        self.label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.labelLimit))
    }
}

/// `POST /api/vaccinations/custom` and `PATCH .../custom/{id}`: the whole
/// definition each time, an empty number as `null`.
public struct CustomVaccineWrite: Encodable, Sendable, Equatable {
    public static let nameLimit = 100

    public let name: String
    public let components: [String]
    public let typicalSeriesDoses: Int?
    public let boosterIntervalMonths: Int?

    /// `nil` while the server would refuse it: it needs a name and at least
    /// one disease.
    public init?(name: String, components: Set<String>, typicalSeriesDoses: Int?, boosterIntervalMonths: Int?) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Catalogue order: the first one is the one a booster is kept under.
        let ordered = VaccineAntigen.slugs.filter(components.contains)
        guard !name.isEmpty, name.count <= Self.nameLimit, !ordered.isEmpty else { return nil }
        self.name = name
        self.components = ordered
        self.typicalSeriesDoses = typicalSeriesDoses
        self.boosterIntervalMonths = boosterIntervalMonths
    }

    /// Whether `stored` is this very definition.
    func describes(_ stored: Vaccination.CustomVaccineRef) -> Bool {
        stored.name == name && Set(stored.components) == Set(components)
            && stored.typicalSeriesDoses == typicalSeriesDoses && stored.boosterIntervalMonths == boosterIntervalMonths
    }

    private enum CodingKeys: String, CodingKey { case name, components, typicalSeriesDoses, boosterIntervalMonths }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(components, forKey: .components)
        try c.encode(typicalSeriesDoses, forKey: .typicalSeriesDoses)
        try c.encode(boosterIntervalMonths, forKey: .boosterIntervalMonths)
    }
}

/// The single antigens of the server's catalogue (`ANTIGEN_SLUGS`), in its
/// order.
public enum VaccineAntigen {
    public static let slugs: [String] = [
        "tetanus", "diphtheria", "pertussis", "polio", "measles", "mumps", "rubella", "varicella", "hib",
        "hepatitis-a", "hepatitis-b", "influenza", "pneumococcal", "herpes-zoster", "rsv", "covid-19", "fsme",
        "hpv", "meningococcal-acwy", "meningococcal-b", "rotavirus", "typhoid", "rabies", "yellow-fever",
        "japanese-encephalitis", "cholera", "dengue", "tuberculosis"
    ]
}

/// Whether a dose can carry a booster reminder, and at which interval the
/// form starts. The intervals are the server catalogue's
/// (`vaccine-catalog.ts`, `boosterIntervalMonths`, 1.50.2) or the own
/// vaccine's; a vaccine without one is never offered.
public struct VaccinationBoosterOffer: Equatable, Sendable {
    public let antigen: String
    public let months: Int

    /// The catalogue entries with an interval: the antigen the server keeps
    /// the reminder under (the entry's first component), and the months.
    private static let catalog: [String: VaccinationBoosterOffer] = [
        "tetanus": .init(antigen: "tetanus", months: 120),
        "diphtheria": .init(antigen: "diphtheria", months: 120),
        "covid-19": .init(antigen: "covid-19", months: 12),
        "influenza": .init(antigen: "influenza", months: 12),
        "fsme": .init(antigen: "fsme", months: 60),
        "typhoid": .init(antigen: "typhoid", months: 36),
        "japanese-encephalitis": .init(antigen: "japanese-encephalitis", months: 12),
        "cholera": .init(antigen: "cholera", months: 24),
        "td": .init(antigen: "tetanus", months: 120),
        "tdap": .init(antigen: "tetanus", months: 120),
        "tdap-ipv": .init(antigen: "tetanus", months: 120)
    ]

    /// The entry behind a slug or an own vaccine, planned or not.
    static func entry(slug: String?, custom: Vaccination.CustomVaccineRef?) -> VaccinationBoosterOffer? {
        if let slug { return catalog[slug] }
        guard let custom, let antigen = custom.components.first, let months = custom.boosterIntervalMonths else { return nil }
        return VaccinationBoosterOffer(antigen: antigen, months: months)
    }

    /// What the form offers: nothing when a booster for the antigen is
    /// already planned (a second one would only move it), or when the
    /// answer held the plans back (`nil`, a grant without the measurements).
    static func resolve(
        slug: String?,
        custom: Vaccination.CustomVaccineRef?,
        renewals: [VaccinationRenewal]?
    ) -> VaccinationBoosterOffer? {
        guard let renewals, let entry = entry(slug: slug, custom: custom) else { return nil }
        return renewals.contains { $0.antigen == entry.antigen } ? nil : entry
    }

    /// The intervals of the web's list, with the vaccine's own among them.
    static func monthChoices(including months: Int) -> [Int] {
        Array(Set([6, 12, 24, 36, 60, 120, months])).sorted()
    }

    /// The planned day a dose's page shows: only on the newest dose of its
    /// antigen, because that is the one the server counts from. `doses` are
    /// newest first.
    static func renewal(
        for dose: Vaccination,
        in renewals: [VaccinationRenewal]?,
        doses: [Vaccination]
    ) -> VaccinationRenewal? {
        func antigen(_ dose: Vaccination) -> String? {
            entry(slug: dose.antigenSlug, custom: dose.customVaccine)?.antigen
        }
        guard let own = antigen(dose), doses.first(where: { antigen($0) == own })?.id == dose.id else { return nil }
        return renewals?.first { $0.antigen == own }
    }
}
