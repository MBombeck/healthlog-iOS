import Foundation

/// **The side-effect taxonomy, one case per server entry (M10, Bughunt 3).**
///
/// Mirrors `SIDE_EFFECT_CATEGORIES` in
/// `src/lib/medications/side-effects/taxonomy.ts` (24 entries in six
/// categories since server 1.51.0; 1.50.0 appended `HEADACHE`). The raw value
/// IS the server entry, so a write names exactly what was picked and a read
/// shows exactly what was stored. The old closed set of eight sent "headache"
/// as `DIZZINESS` (the server had no headache entry) and folded twelve entries
/// into ``unknown``.
///
/// ``headache`` is offered only while the server lists
/// `medication.side-effect-headache` (``pickerCases(headacheOffered:)``); a
/// server before 1.50 refuses the entry. Reading a stored `HEADACHE` row needs
/// no key. ``skinReaction`` and ``other`` (server 1.51.0) are in no built-in
/// group: only the server's own list offers them (``SideEffectChoices``).
///
/// Rows stored on the device before this change carry the old lowercase raw
/// strings; ``init(storedRaw:)`` reads them as the entry they were sent as.
public enum SideEffectKind: String, CaseIterable, Sendable, Hashable {
    // Gastrointestinal
    case nausea = "NAUSEA"
    case vomiting = "VOMITING"
    case diarrhea = "DIARRHEA"
    case constipation = "CONSTIPATION"
    case abdominalPain = "ABDOMINAL_PAIN"
    // Metabolic
    case hypoglycemiaSymptoms = "HYPOGLYCEMIA_SYMPTOMS"
    case dehydration = "DEHYDRATION"
    case anorexia = "ANOREXIA"
    case electrolyteFatigue = "ELECTROLYTE_FATIGUE"
    // Injection site
    case injectionRedness = "INJECTION_REDNESS"
    case injectionSwelling = "INJECTION_SWELLING"
    case injectionBruising = "INJECTION_BRUISING"
    case injectionInduration = "INJECTION_INDURATION"
    // Cognitive
    case brainFog = "BRAIN_FOG"
    case dizziness = "DIZZINESS"
    /// Server 1.50.0 (`medication.side-effect-headache`).
    case headache = "HEADACHE"
    case lowMood = "LOW_MOOD"
    case lowEnergy = "LOW_ENERGY"
    // GLP-1 specific
    case earlySatiety = "EARLY_SATIETY"
    case gastroparesisLike = "GASTROPARESIS_LIKE"
    case dysgeusia = "DYSGEUSIA"
    case gallbladderDiscomfort = "GALLBLADDER_DISCOMFORT"
    // General (server 1.51.0)
    case skinReaction = "SKIN_REACTION"
    /// Says nothing without its note.
    case other = "OTHER"
    /// **Sentinel for a server entry this build cannot map.** Never offered,
    /// never written (``serverEntry`` is `nil`), never read as a symptom.
    case unknown = "__unknown__"

    /// The five categories of the built-in list in the web's order, each with
    /// its entries, for a server that sends no list of its own.
    public enum Category: String, CaseIterable, Sendable {
        case gastrointestinal, metabolic, injectionSite, cognitive, glp1Specific

        public var kinds: [SideEffectKind] {
            switch self {
            case .gastrointestinal: [.nausea, .vomiting, .diarrhea, .constipation, .abdominalPain]
            case .metabolic: [.hypoglycemiaSymptoms, .dehydration, .anorexia, .electrolyteFatigue]
            case .injectionSite: [.injectionRedness, .injectionSwelling, .injectionBruising, .injectionInduration]
            case .cognitive: [.brainFog, .dizziness, .headache, .lowMood, .lowEnergy]
            case .glp1Specific: [.earlySatiety, .gastroparesisLike, .dysgeusia, .gallbladderDiscomfort]
            }
        }

        /// The groups the picker offers for one medication. The server takes
        /// every entry for every medication; a tablet is just not asked about
        /// its injection site, and only a GLP-1 medication about the entries
        /// grouped under that class.
        public static func offered(for medication: Medication) -> [Category] {
            let isGLP1 = medication.treatmentClass?.uppercased() == "GLP1"
            return allCases.filter { category in
                switch category {
                case .injectionSite: medication.isInjection
                case .glp1Specific: isGLP1
                case .gastrointestinal, .metabolic, .cognitive: true
                }
            }
        }

        /// ``kinds`` as the picker offers them: without ``headache`` while the
        /// server does not list `medication.side-effect-headache`.
        public func pickerKinds(headacheOffered: Bool) -> [SideEffectKind] {
            headacheOffered ? kinds : kinds.filter { $0 != .headache }
        }
    }

    /// The kinds the picker may offer: every entry, none of them the sentinel,
    /// and ``headache`` only when the server takes it.
    public static func pickerCases(headacheOffered: Bool) -> [SideEffectKind] {
        Category.allCases.flatMap { $0.pickerKinds(headacheOffered: headacheOffered) }
    }

    /// The `entry` a `POST` names; `nil` for ``unknown``, which is the write gate.
    public var serverEntry: String? {
        self == .unknown ? nil : rawValue
    }

    /// A server row's entry. An unmapped entry is ``unknown``, never a symptom.
    public static func from(serverEntry: String) -> SideEffectKind {
        if let kind = SideEffectKind(rawValue: serverEntry), kind != .unknown { return kind }
        UnknownServerEnumLog.noteFirstSighting(
            of: serverEntry, vocabulary: "side-effect entry", consequence: "row kept, reported as no particular symptom"
        )
        return .unknown
    }

    /// The raw strings the picker stored before M10, with the entry each
    /// one was sent to the server as. `headache` went out as `DIZZINESS`, and
    /// the server keeps it as that, so it stays ``dizziness`` here even now
    /// that ``headache`` exists: the device shows what the server holds.
    static let legacyRaw: [String: SideEffectKind] = [
        "nausea": .nausea,
        "vomiting": .vomiting,
        "constipation": .constipation,
        "diarrhea": .diarrhea,
        "fatigue": .lowEnergy,
        "appetite_loss": .anorexia,
        "injection_site_reaction": .injectionRedness,
        "headache": .dizziness
    ]

    /// A row written before M10: its severity is the old 0 to 3 slider.
    static func isLegacyRaw(_ raw: String) -> Bool {
        legacyRaw[raw] != nil
    }

    /// A stored raw string, old or new; `nil` for one no build wrote.
    public init?(storedRaw raw: String) {
        if let kind = Self.legacyRaw[raw] {
            self = kind
        } else {
            self.init(rawValue: raw)
        }
    }
}

/// **Severity on the server's 1 to 5 scale (M10).** The web shows five steps
/// (`SIDE_EFFECT_SEVERITY_LADDER`); the app used to offer three and map them
/// to 1, 3 and 5. Only rows stored before that change still need converting.
public enum SideEffectSeverityBridge {
    /// The old 0 to 3 slider on the server scale: 0 and 1 mild, 2 moderate
    /// (3), 3 severe (5), exactly what was sent at the time.
    public static func toServer(_ legacy: Int) -> Int {
        switch max(0, min(3, legacy)) {
        case 0, 1: 1
        case 2: 3
        default: 5
        }
    }

    /// The web's label key suffix for a server severity
    /// (`severityLikertLabel`).
    public static func labelKey(_ likert: Int) -> String? {
        switch likert {
        case 1: "mild"
        case 2: "moderate"
        case 3: "significant"
        case 4: "severe"
        case 5: "verySevere"
        default: nil
        }
    }
}
