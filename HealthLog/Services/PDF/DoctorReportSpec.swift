import Foundation

/// **Local Doctor Report — Spec.**
///
/// Sendable plan struct that captures every byte of content destined for
/// the PDF. The renderer-actor walks this struct top-to-bottom and emits
/// one section per non-nil field, in the order declared below. The plan
/// is **derived once on the @MainActor** from the live stores (so the
/// renderer can stay isolation-free) and then handed to the actor for
/// drawing.
///
/// **Boundary:** this is a pure data container — no fetching, no rendering.
/// Building blocks live next to the data fields so the unit-test surface
/// is "given a snapshot, the spec contains exactly these section bodies".
public struct DoctorReportSpec: Sendable, Equatable {
    public let cover: Cover
    public let vitals: VitalsSummary?
    public let charts: ChartsBlock?
    public let medications: MedicationsBlock?
    public let adherence: AdherenceBlock?
    public let mood: MoodBlock?
    /// v1.18.1 — lab results destined for a FHIR `Observation` per row
    /// (category `laboratory`). `nil` when the `labs` module is off or there
    /// are no results. PDF rendering of labs is out of scope for now — the
    /// block feeds the FHIR bundle only.
    public let labs: LabsBlock?
    /// v1.18.1 — illness/condition episodes destined for a FHIR `Condition`
    /// per episode (+ supporting day-log `Observation`s). `nil` when the
    /// `illness` module is off or there are no episodes.
    public let illnesses: IllnessBlock?
    /// Server 1.50 — imaging exams destined for one FHIR `DiagnosticReport`
    /// each (category RAD, LOINC 18748-4), as the server's export. `nil` when
    /// the `imaging` module is off or there is no exam. FHIR only.
    public let imaging: ImagingBlock?
    public let footer: Footer
    /// The account's glucose unit, for the PDF only: the vitals
    /// table and the glucose chart print in it. Every glucose value in this spec
    /// stays canonical mg/dL, because the FHIR bundle built from the same spec
    /// must carry UCUM mg/dL (`DoctorReportToFHIRBundle` never reads this).
    public let glucoseUnit: GlucoseUnit
    /// The account's unit system and weight unit, for the PDF
    /// only: weight, temperature and waist print in them on an imperial
    /// account. Values stay canonical here for the same FHIR reason.
    public let accountUnits: UnitPreferences

    /// The units the PDF prints in: the account's, glucose from
    /// ``glucoseUnit``, blood pressure always mmHg (the clinical convention the
    /// report keeps whatever the device pick).
    public var printUnits: UnitPreferences {
        UnitPreferences(weight: accountUnits.weight, bloodPressure: .mmHg, glucose: glucoseUnit, system: accountUnits.system)
    }

    public init(
        cover: Cover,
        vitals: VitalsSummary?,
        charts: ChartsBlock?,
        medications: MedicationsBlock?,
        adherence: AdherenceBlock?,
        mood: MoodBlock?,
        labs: LabsBlock? = nil,
        illnesses: IllnessBlock? = nil,
        imaging: ImagingBlock? = nil,
        footer: Footer,
        glucoseUnit: GlucoseUnit = .mgdL,
        accountUnits: UnitPreferences = .standard
    ) {
        self.cover = cover
        self.vitals = vitals
        self.charts = charts
        self.medications = medications
        self.adherence = adherence
        self.mood = mood
        self.labs = labs
        self.illnesses = illnesses
        self.imaging = imaging
        self.footer = footer
        self.glucoseUnit = glucoseUnit
        self.accountUnits = accountUnits
    }

    // MARK: - Cover

    public struct Cover: Sendable, Equatable {
        public let patientName: String
        /// Extended patient-identity fields. A doctor report needs
        /// the full legal name + insurer + KVNR; each is omitted from the
        /// cover (and the FHIR Patient) when `nil`/empty. `insuranceNumber`
        /// is sensitive PII — it lives only on this in-memory spec and the
        /// drawn PDF bytes, and is **never** logged.
        public let fullName: String?
        public let insurerName: String?
        public let insuranceNumber: String?
        /// The number in its country's form, from the server
        /// (`insuranceNumberDisplay`). The cover prints it; FHIR carries the
        /// stored `insuranceNumber`. `nil` on a server without the key.
        public let insuranceNumberDisplay: String?
        /// ISO alpha-2 country of the number; `nil` reads as `DE`.
        public let insuranceNumberCountry: String?
        /// The US plan's group number, printed beside the member ID.
        public let insuranceGroupNumber: String?
        /// Insurer IKNR (9-digit Institutionskennzeichen). Feeds the
        /// FHIR `Coverage` payor → contained `Organization.identifier`
        /// (`http://fhir.de/sid/arge-ik/iknr`). Identifying PII — in-memory
        /// on the spec only, never logged.
        public let insurerIkNumber: String?
        public let periodStart: Date
        public let periodEnd: Date
        public let generatedAt: Date
        public let appVersion: String
        public let locale: ReportLocale

        public init(
            patientName: String,
            fullName: String? = nil,
            insurerName: String? = nil,
            insuranceNumber: String? = nil,
            insurerIkNumber: String? = nil,
            insuranceNumberDisplay: String? = nil,
            insuranceNumberCountry: String? = nil,
            insuranceGroupNumber: String? = nil,
            periodStart: Date,
            periodEnd: Date,
            generatedAt: Date,
            appVersion: String,
            locale: ReportLocale
        ) {
            self.patientName = patientName
            self.fullName = fullName
            self.insurerName = insurerName
            self.insuranceNumber = insuranceNumber
            self.insurerIkNumber = insurerIkNumber
            self.insuranceNumberDisplay = insuranceNumberDisplay
            self.insuranceNumberCountry = insuranceNumberCountry
            self.insuranceGroupNumber = insuranceGroupNumber
            self.periodStart = periodStart
            self.periodEnd = periodEnd
            self.generatedAt = generatedAt
            self.appVersion = appVersion
            self.locale = locale
        }
    }

    // MARK: - Vitals summary

    public struct VitalsSummary: Sendable, Equatable {
        public let rows: [Row]

        public init(rows: [Row]) {
            self.rows = rows
        }

        public struct Row: Sendable, Equatable, Identifiable {
            public let kind: MetricKind
            public let mean: Double
            public let median: Double
            public let min: Double
            public let max: Double
            public let count: Int
            /// Secondary mean for blood-pressure (diastolic). `nil` for every
            /// other metric. Mirrors `MeasurementValue.bloodPressure` shape.
            public let secondaryMean: Double?

            public var id: String {
                kind.rawValue
            }

            public init(
                kind: MetricKind,
                mean: Double,
                median: Double,
                min: Double,
                max: Double,
                count: Int,
                secondaryMean: Double? = nil
            ) {
                self.kind = kind
                self.mean = mean
                self.median = median
                self.min = min
                self.max = max
                self.count = count
                self.secondaryMean = secondaryMean
            }
        }
    }

    // MARK: - Charts

    public struct ChartsBlock: Sendable, Equatable {
        public let series: [Series]

        public init(series: [Series]) {
            self.series = series
        }

        public struct Series: Sendable, Equatable, Identifiable {
            public let kind: MetricKind
            public let points: [Point]

            public var id: String {
                kind.rawValue
            }

            public init(kind: MetricKind, points: [Point]) {
                self.kind = kind
                self.points = points
            }
        }

        public struct Point: Sendable, Equatable {
            public let at: Date
            public let value: Double
            /// Diastolic value for blood-pressure series. `nil` elsewhere.
            public let secondary: Double?

            public init(at: Date, value: Double, secondary: Double? = nil) {
                self.at = at
                self.value = value
                self.secondary = secondary
            }
        }
    }

    // MARK: - Medications

    public struct MedicationsBlock: Sendable, Equatable {
        public let active: [Row]
        public let archived: [Row]

        public init(active: [Row], archived: [Row]) {
            self.active = active
            self.archived = archived
        }

        public struct Row: Sendable, Equatable, Identifiable {
            public let id: String
            public let name: String
            /// As stored, for the FHIR file; the printed page words it in the
            /// report's language (``DoctorReportStrings/dose(_:_:)``).
            public let dose: String
            public let treatmentClass: String?
            public let schedule: String

            public init(id: String, name: String, dose: String, treatmentClass: String?, schedule: String) {
                self.id = id
                self.name = name
                self.dose = dose
                self.treatmentClass = treatmentClass
                self.schedule = schedule
            }
        }
    }

    // MARK: - Adherence

    /// **Adherence is the server's, for the window the server
    /// computes.** The report used to divide today's intakes by today's slots
    /// and print that as the adherence of a 30- to 365-day period. It now
    /// carries the server's cadence-aware `compliance30` per medication
    /// (`GET /api/medications/compliance`) with its window stated, and says
    /// so when the report period differs or the server could not be reached.
    /// Nothing here is computed on the device, and there is no invented
    /// "overall" figure: the server publishes none.
    public struct AdherenceBlock: Sendable, Equatable {
        public enum Availability: Sendable, Equatable {
            /// Rows come from the server.
            case server
            /// The server could not be asked (offline) — the
            /// section says adherence is not available instead of computing it.
            case unavailable
        }

        public let availability: Availability
        /// The window the server's rates cover (`compliance30` → 30).
        public let windowDays: Int
        /// The report period the reader chose.
        public let periodDays: Int
        public let perMedication: [Row]
        /// #126 P2 (server v1.42.0) — the server's ONE figure for the whole
        /// account over the same window (`meta.aggregate`, weighted by expected
        /// doses). `nil` on an older server: the report never averages rows.
        public let account: AccountFigure?

        public init(
            availability: Availability,
            windowDays: Int,
            periodDays: Int,
            perMedication: [Row],
            account: AccountFigure? = nil
        ) {
            self.availability = availability
            self.windowDays = windowDays
            self.periodDays = periodDays
            self.perMedication = perMedication
            self.account = account
        }

        /// The account figure as the server resolved it.
        public struct AccountFigure: Sendable, Equatable {
            public let rate: Int
            public let taken: Int
            /// `taken + missed`, as for a row.
            public let expected: Int
            public let medicationCount: Int

            public init(rate: Int, taken: Int, expected: Int, medicationCount: Int) {
                self.rate = rate
                self.taken = taken
                self.expected = expected
                self.medicationCount = medicationCount
            }
        }

        /// `false` → the section states that the server's window is not the
        /// report period.
        public var windowMatchesPeriod: Bool {
            windowDays == periodDays
        }

        public struct Row: Sendable, Equatable, Identifiable {
            public let medicationId: String
            public let medicationName: String
            /// `false` → NO_LOCAL_SCHEDULE: no rate exists for this medication.
            public let applicable: Bool
            /// The server's rounded rate, taken and `taken + missed`.
            public let rate: Int?
            public let taken: Int?
            public let expected: Int?

            public var id: String {
                medicationId
            }

            public init(
                medicationId: String,
                medicationName: String,
                applicable: Bool,
                rate: Int?,
                taken: Int?,
                expected: Int?
            ) {
                self.medicationId = medicationId
                self.medicationName = medicationName
                self.applicable = applicable
                self.rate = rate
                self.taken = taken
                self.expected = expected
            }
        }
    }

    // MARK: - Mood

    public struct MoodBlock: Sendable, Equatable {
        public let sparkline: [Point]
        public let dominantTags: [TagCount]
        public let averageScore: Double
        public let count: Int

        public init(sparkline: [Point], dominantTags: [TagCount], averageScore: Double, count: Int) {
            self.sparkline = sparkline
            self.dominantTags = dominantTags
            self.averageScore = averageScore
            self.count = count
        }

        public struct Point: Sendable, Equatable {
            public let at: Date
            public let score: Int

            public init(at: Date, score: Int) {
                self.at = at
                self.score = score
            }
        }

        public struct TagCount: Sendable, Equatable, Identifiable {
            public let tag: String
            public let count: Int

            public var id: String {
                tag
            }

            public init(tag: String, count: Int) {
                self.tag = tag
                self.count = count
            }
        }
    }

    // MARK: - Labs (v1.18.1)

    /// Lab results for the FHIR export. Each row maps to one `Observation`
    /// (category `laboratory`). The DTO is already `Sendable`+`Equatable`, so
    /// the block carries it verbatim — the FHIR assembler reads `value`,
    /// `unit`, `analyte`, `biomarkerId`/`isLinked`, `referenceLow`/`High`,
    /// `rangeStatus`, and `takenAt` directly.
    public struct LabsBlock: Sendable, Equatable {
        public let results: [LabResultDTO]

        public init(results: [LabResultDTO]) {
            self.results = results
        }
    }

    // MARK: - Illness / Conditions (v1.18.1)

    /// Illness/condition episodes for the FHIR export. Each episode maps to one
    /// `Condition`; the (optional) day-logs map to supporting `Observation`s
    /// linked back to that Condition. Day-logs are keyed by `episodeId` so the
    /// assembler can attach them to the right Condition without recomputing.
    public struct IllnessBlock: Sendable, Equatable {
        public let episodes: [IllnessEpisodeDTO]
        /// Day-logs grouped by `episodeId`. Empty when the export carries
        /// episodes only (no per-day detail fetched).
        public let dayLogsByEpisode: [String: [IllnessDayLogDTO]]

        public init(
            episodes: [IllnessEpisodeDTO],
            dayLogsByEpisode: [String: [IllnessDayLogDTO]] = [:]
        ) {
            self.episodes = episodes
            self.dayLogsByEpisode = dayLogsByEpisode
        }
    }

    // MARK: - Imaging (server 1.50)

    /// The imaging exams for the FHIR export, oldest first like the server's
    /// report data.
    public struct ImagingBlock: Sendable, Equatable {
        public let exams: [ImagingExam]

        public init(exams: [ImagingExam]) {
            self.exams = exams.sorted { ($0.dayKey ?? "", $0.id) < ($1.dayKey ?? "", $1.id) }
        }

        /// The exams whose day lies in the report window, both ends taken as
        /// calendar days in `calendar`'s zone; `nil` when none does, so the
        /// report carries no empty imaging section. The window is the one the
        /// report states (#1672: the table listed every exam ever recorded).
        public func within(start: Date, end: Date, calendar: Calendar = .current) -> ImagingBlock? {
            let first = CalendarDate.key(forPicked: start, calendar: calendar)
            let last = CalendarDate.key(forPicked: end, calendar: calendar)
            let kept = exams.filter { exam in
                guard let day = exam.dayKey else { return false }
                return day >= first && day <= last
            }
            return kept.isEmpty ? nil : ImagingBlock(exams: kept)
        }
    }

    // MARK: - Footer

    public struct Footer: Sendable, Equatable {
        /// MDR + Class-IIa boundary — verbatim string baked at spec time so
        /// the renderer cannot accidentally rewrite it. Operator copy-deck
        /// is locked: see `DoctorReportLocalSpecTests.footerDisclaimer*`.
        public let disclaimer: String

        public init(disclaimer: String) {
            self.disclaimer = disclaimer
        }
    }
}

// MARK: - Locale gate

/// Report locale — one per interface language (DE, EN, NL, KO, ES). Forced at
/// spec-build time so the renderer's date-formatter + section-titles agree
/// on one language, even when the system locale differs (operator may share
/// the PDF with an English-speaking specialist).
public enum ReportLocale: String, Sendable, Equatable, CaseIterable {
    case de
    case en
    case nl
    case ko
    case es
    case ru
    /// The bundle tag, like `AppLanguage.zhHans`: the report's own table is
    /// read from `zh-Hans.lproj`. The server takes `zh-CN`, which
    /// ``ReportLocale/exportServerCode(serverAcceptsDutch:serverAcceptsKorean:serverAcceptsSpanish:serverAcceptsChinese:)``
    /// answers for it.
    case zhHans = "zh-Hans"

    /// The report language for an interface language. Exhaustive on purpose:
    /// a new `AppLanguage` must not compile until the report speaks it.
    public init(_ language: AppLanguage) {
        switch language {
        case .de: self = .de
        case .en: self = .en
        case .nl: self = .nl
        case .ko: self = .ko
        case .es: self = .es
        case .ru: self = .ru
        case .zhHans: self = .zhHans
        }
    }

    public var bcp47: String {
        rawValue
    }

    /// The language's home locale (`de_DE`, `en_US`, `nl_NL`, `ko_KR`, `es_ES`), from
    /// `AppLanguage`. Deliberately not the device region: the report is read
    /// by someone else, often elsewhere (see `ReportLocale+Language.swift`).
    public var foundationIdentifier: String {
        appLanguage.homeLocaleIdentifier
    }
}

// MARK: - Selection (user-facing toggles)

/// The seven sections the user can toggle from the export-screen. Cover
/// + Footer always render. Each toggle independently maps to the
/// matching `DoctorReportSpec.*` field staying non-nil after fetching.
public struct DoctorReportSectionSelection: Sendable, Equatable {
    public var vitals: Bool
    public var charts: Bool
    public var medications: Bool
    public var adherence: Bool
    public var mood: Bool

    public init(
        vitals: Bool = true,
        charts: Bool = true,
        medications: Bool = true,
        adherence: Bool = true,
        mood: Bool = true
    ) {
        self.vitals = vitals
        self.charts = charts
        self.medications = medications
        self.adherence = adherence
        self.mood = mood
    }

    public static let all = Self()
    public static let none = Self(
        vitals: false,
        charts: false,
        medications: false,
        adherence: false,
        mood: false
    )
}

// MARK: - Locked disclaimer strings (MDR / Class-IIa boundary)

/// Verbatim copy locked by the operator (Phase T-7 dispatch). Any change
/// here is a compliance-affecting copy edit — must go through the operator + the
/// MDR-disclaimer test (`DoctorReportLocalSpecTests.footerDisclaimer*`).
/// Since 1.5 the text is the medical key `report.disclaimer` of
/// `DoctorReport.xcstrings`; a language other than German stays
/// `needs_review` until a person signs it off.
public enum DoctorReportDisclaimer {
    public static var de: String {
        text(for: .de)
    }

    public static var en: String {
        text(for: .en)
    }

    public static var nl: String {
        text(for: .nl)
    }

    public static func text(for locale: ReportLocale) -> String {
        DoctorReportStrings.text(.disclaimer, locale)
    }
}

public extension DoctorReportSpec.Cover {
    /// The number the cover prints: the server's display form, else the
    /// stored value. The app never writes the number in a country's form.
    var insuranceNumberLine: String? {
        let stored = insuranceNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored, !stored.isEmpty else { return nil }
        let display = insuranceNumberDisplay?.trimmingCharacters(in: .whitespacesAndNewlines)
        return display.flatMap { $0.isEmpty ? nil : $0 } ?? stored
    }

    /// The group number the cover prints: only beside a number, and only
    /// for a US plan (the server keeps it for no other country).
    var insuranceGroupNumberLine: String? {
        guard insuranceNumberLine != nil,
              InsuranceNumberCountry.hasGroupNumber(InsuranceNumberCountry.resolve(insuranceNumberCountry)),
              let group = insuranceGroupNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
              !group.isEmpty else { return nil }
        return group
    }
}
