import Foundation

// MARK: - Shared WatchConnectivity contract (iPhone app ⇄ HealthLog watchOS companion)

//
// **watchOS companion.** This file is the ONLY code shared
// between the phone app and the watch app (compiled into both via source
// membership). It is intentionally **Foundation-only** and references no
// app `Models` type, so the watch target stays thin — it never imports the
// `Medication` / `MedicationIntake` / `IntakeStatus` types, the APIClient,
// the Outbox, or any auth surface.
//
// Direction of travel:
//  - **Phone → Watch:** the phone pushes a `WatchSnapshot` via
//    `WCSession.updateApplicationContext` (latest-wins, coalesced) whenever
//    the medication schedule / today's intakes / latest mood change. The
//    watch renders it offline-safe.
//  - **Watch → Phone:** the watch sends a `WatchAction` via
//    `WCSession.transferUserInfo` (durable FIFO, survives reboot, wakes the
//    phone in background). The phone funnels it into the EXISTING
//    server-first store/Outbox pipeline — one write path, no duplication.
//
// `WatchIntakeStatus` mirrors the rawValues of the app's `IntakeStatus`
// (`taken` / `skipped` / `snoozed`) so the phone can bridge with
// `IntakeStatus(rawValue:)` without the watch importing the enum.

/// The three actionable intake transitions the watch can request. Raw
/// values are bit-identical to the app's `IntakeStatus` cases so the phone
/// bridges with `IntakeStatus(rawValue: watchStatus.rawValue)`.
public enum WatchIntakeStatus: String, Codable, Sendable, Hashable {
    case taken
    case skipped
    case snoozed
}

/// The small set of manual-entry measurements the watch can quick-capture at
/// the wrist. Raw values are bit-identical to the app's `MetricKind` cases so
/// the phone bridges with `MetricKind(rawValue: watchKind.rawValue)` without
/// the watch target importing the (large) `MetricKind` enum or any `Models`
/// type. These are deliberately the four numeric, manual-friendly kinds — a
/// single scalar (or the BP systolic/diastolic pair) the Digital Crown can
/// enter in seconds; richer kinds stay on the phone's `MeasureSheet`.
public enum WatchMeasurementKind: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case weight
    case bloodPressure
    case glucose
    case pulse

    public var id: String {
        rawValue
    }

    /// The symbol of the kind on the iPhone (`MetricKind.descriptor`), which
    /// the watch targets do not have; `WatchSnapshotBuilderTests` holds the
    /// two together.
    public var symbol: String {
        switch self {
        case .weight: "scalemass"
        case .bloodPressure: "waveform.path.ecg"
        case .glucose: "drop.fill"
        case .pulse: "heart.fill"
        }
    }

    /// The pulse bounds the phone's `MeasurementRanges` accepts for a typed
    /// pulse. The optional pulse after a wrist blood-pressure reading uses the
    /// same bounds, so the watch never sends one the phone would refuse.
    public static let pulseRange: ClosedRange<Double> = 30 ... 250
}

/// One measurement the phone writes for a wrist quick-capture.
public struct WatchMeasurementCapture: Sendable, Equatable {
    public let kind: WatchMeasurementKind
    public let value: Double
    /// The BP diastolic, `nil` for scalar kinds.
    public let secondary: Double?

    public init(kind: WatchMeasurementKind, value: Double, secondary: Double? = nil) {
        self.kind = kind
        self.value = value
        self.secondary = secondary
    }
}

/// The glanceable state the phone pushes to the watch. Small, `Codable`,
/// `Sendable`. Carries only what the watch renders — no tokens, no server
/// URL, no note/tag free-text (PHI-adjacent).
public struct WatchSnapshot: Codable, Sendable, Equatable {
    /// A single actionable / recently-acted dose in today's universe. The
    /// `id` is the derived-intake id the phone's `MedicationsStore`
    /// understands (a real server intake id OR a `synth:`-prefixed
    /// placeholder) — the watch echoes it back verbatim in the action so
    /// the phone routes through `markIntakeQuick` (the WriteOutcome quick-mark
    /// path with the `min(scheduledAt, now)` clamp).
    public struct Dose: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let medicationName: String
        /// Free dose text, e.g. "1000 IE". Empty when the med has none.
        public let doseText: String
        public let scheduledAt: Date
        /// `true` once taken today (row shows a check + dims).
        public let isTaken: Bool
        /// `true` for a dose still awaiting action (pending / overdue, not
        /// yet taken or skipped) — these are the rows the watch lets the
        /// user act on.
        public let isActionable: Bool
        /// `true` for injection meds (syringe glyph; the site itself is set
        /// on the phone, not the watch).
        public let isInjection: Bool
        /// #364 — the last moment the phone widget names this dose (the
        /// schedule's own grace). `nil` from an older phone build.
        public let openUntil: Date?
        /// The time a snoozed dose was moved to.
        public let snoozedUntil: Date?
        /// The dose's phase as the phone knows it: a `MedicationDosePhase` raw
        /// value or ``snoozedPhase``. A plain string, so a word this build
        /// does not know costs nothing.
        public let phase: String?
        /// `false` when the phone widget never names this dose (reminders off
        /// for the medication). `nil` from an older phone build.
        public let isReminded: Bool?
        /// #366 — the medication of this dose. The row of one slot can
        /// change its ``id``; medication and time stay.
        public let medicationID: String?
        /// #366 — `true` for a dose of the day before that is still open.
        /// It leaves the list when its time is over and is not in the counts.
        public let isFromDayBefore: Bool?
        /// #366 — when the state of this one dose last matched the server,
        /// for a dose no list of today names. `nil` for every other dose: the
        /// snapshot's ``WatchSnapshot/dosesAsOf`` counts.
        public internal(set) var asOf: Date?
        /// #366 — `true` when only this phone knows the dose as taken or
        /// skipped so far. Taken back or given up, it is open again
        /// (``WatchSnapshot/resolving(_:)``).
        public internal(set) var isUnsynced: Bool?
        /// The last moment the dose can still be taken; past ``openUntil`` it
        /// is overdue until then. `nil` from an older phone build.
        public let takeableUntil: Date?

        /// The ``phase`` of a snoozed dose.
        public static let snoozedPhase = "snoozed"

        public init(
            id: String,
            medicationName: String,
            doseText: String,
            scheduledAt: Date,
            isTaken: Bool,
            isActionable: Bool,
            isInjection: Bool,
            openUntil: Date? = nil,
            snoozedUntil: Date? = nil,
            phase: String? = nil,
            isReminded: Bool? = nil,
            medicationID: String? = nil,
            isFromDayBefore: Bool? = nil,
            asOf: Date? = nil,
            isUnsynced: Bool? = nil,
            takeableUntil: Date? = nil
        ) {
            self.takeableUntil = takeableUntil
            self.asOf = asOf
            self.isUnsynced = isUnsynced
            self.isFromDayBefore = isFromDayBefore
            self.medicationID = medicationID
            self.id = id
            self.medicationName = medicationName
            self.doseText = doseText
            self.scheduledAt = scheduledAt
            self.isTaken = isTaken
            self.isActionable = isActionable
            self.isInjection = isInjection
            self.openUntil = openUntil
            self.snoozedUntil = snoozedUntil
            self.phase = phase
            self.isReminded = isReminded
        }
    }

    /// The latest Personal Health Score,
    /// for the watch-face score-ring complication. Mirrors the server value +
    /// band token verbatim (never recomputed). The complication paints the ring
    /// fraction from `score / 100` and maps the band to the signal colour,
    /// matching the in-app `HLScoreRing` / phone score widget.
    public struct HealthScoreGlance: Codable, Sendable, Equatable {
        /// Composite Personal Health Score, clamped 0…100 on construction.
        public let score: Int
        /// Server band token (`"green"` / `"yellow"` / `"red"`), or `nil` when
        /// the server emitted no band — the complication then stays neutral
        /// (#115 B7; it used to derive ≥ 70 / ≥ 40 thresholds of its own).
        public let band: String?
        /// #366 (F13) — when the server gave this score. `nil` from an
        /// older phone build.
        public let asOf: Date?

        public init(score: Int, band: String?, asOf: Date? = nil) {
            self.score = max(0, min(100, score))
            self.band = band
            self.asOf = asOf
        }

        /// Ring fill fraction, `score / 100`, clamped `0…1`.
        public var fraction: Double {
            max(0, min(1, Double(score) / 100))
        }

        /// Resolved band token (`"green"` / `"yellow"` / `"red"`) the
        /// complication colours its signal by: the server band, or `nil`
        /// (neutral) when there is none or it is unknown. #115 B7 removed the
        /// numeric fallback (≥ 70 / ≥ 40) — a verdict the server never made.
        /// Pulled into the shared contract so it's unit-testable without a
        /// WidgetKit host (the complication itself isn't reachable from tests).
        public var signalBand: String? {
            switch band {
            case "green", "yellow", "red": band
            default: nil
            }
        }
    }

    /// The most-recent measurement reading,
    /// for the watch-face latest-measurement complication. The phone pre-formats
    /// `formattedValue` through the canonical descriptor formatter (so the
    /// complication shows the SAME string the dashboard tile does) and carries
    /// the unit + SF Symbol + timestamp. No note, no source — value-free beyond
    /// the reading itself.
    public struct LatestMeasurement: Codable, Sendable, Equatable {
        /// `MetricKind` raw value (e.g. `"weight"`, `"bloodPressure"`).
        public let kindRaw: String
        /// Localized metric title, e.g. "Blood pressure".
        public let title: String
        /// Pre-formatted primary value, e.g. "72.4" / "128/82" — exactly the
        /// string the in-app tile renders (em-dash for a non-finite reading).
        public let formattedValue: String
        /// Unit suffix, e.g. "kg" / "mmHg" / "" (cumulative kinds carry none).
        public let unit: String
        /// SF Symbol identifier for the kind.
        public let symbol: String
        /// When the reading was recorded — drives the relative-time sub-line.
        public let recordedAt: Date

        public init(
            kindRaw: String,
            title: String,
            formattedValue: String,
            unit: String,
            symbol: String,
            recordedAt: Date
        ) {
            self.kindRaw = kindRaw
            self.title = title
            self.formattedValue = formattedValue
            self.unit = unit
            self.symbol = symbol
            self.recordedAt = recordedAt
        }
    }

    /// Today's actionable + recently-acted doses, soonest-first.
    public internal(set) var doses: [Dose]
    /// Today's total scheduled count (for the "x/y" compliance line).
    public internal(set) var scheduledCount: Int
    /// Doses already taken today.
    public internal(set) var takenCount: Int
    /// Most-recent mood score 1…5 logged *today*, or `nil` if none today.
    /// Kept as a quiet "last logged" hint — NOT a day-level lock; the watch
    /// allows unlimited mood check-ins/day.
    public internal(set) var recentMoodScore: Int?
    /// How many mood entries were logged *today* (caller-locale day). Drives
    /// the wrist's quiet "N today" subhead. Tolerant-decodes to 0 for an
    /// older/partial blob.
    public internal(set) var moodCountToday: Int
    /// `false` when the phone can't accept writes (no auth token) — the watch
    /// shows a calm "sign in on iPhone" state. `true` when the phone is signed
    /// in, so the watch lets the user log mood / mark intakes.
    public let signedIn: Bool
    /// The latest server-resolved Personal
    /// Health Score, for the watch-face health-score-ring complication. `nil`
    /// until the dashboard score has loaded (or on logout). Mirrored verbatim
    /// from the server — the watch never recomputes it (server-first).
    public internal(set) var healthScore: HealthScoreGlance?
    /// The most-recent measurement reading,
    /// for the watch-face latest-measurement complication. Carries a single
    /// pre-formatted value (formatted phone-side through the canonical
    /// `MetricKindDescriptor` formatter so it matches the dashboard tile) plus
    /// its unit + symbol + timestamp. `nil` until a measurement has loaded.
    public internal(set) var latestMeasurement: LatestMeasurement?
    /// The account's glucose unit, which the wrist enters glucose
    /// in. mg/dL when the phone did not say (a blob from an older phone build).
    public let glucoseUnit: WatchGlucoseUnit
    /// #365 — the units the app shows weight and blood pressure in. kg
    /// and mmHg when the phone did not say (an older phone build).
    public let weightUnit: WatchWeightUnit
    public let bloodPressureUnit: WatchBloodPressureUnit
    /// #191 — the account's snooze span, so the wrist's "Remind me later
    /// (30 min)" names what the phone will do. 30 for an older phone build.
    public let snoozeMinutes: Int
    /// When the snapshot was generated (staleness / debugging).
    public internal(set) var generatedAt: Date
    /// **H2** — when the phone's dose state last matched the server (its
    /// `doseConfirmation.asOf`). `generatedAt` is restamped by every mood,
    /// score or measurement change; this is the age of the doses themselves.
    /// `nil` from an older phone build: the doses count as before.
    public internal(set) var dosesAsOf: Date?
    /// #9 — an opaque hash of the signed-in account (``WatchOwnerHash``).
    /// The watch copies it into every action it sends, and the phone drops an
    /// action that names another account: one tapped for A and delivered
    /// after a switch to B must not land in B's record. `nil` while signed
    /// out and from an older phone build.
    public let ownerHash: String?
    /// #364 — the ``Dose/id`` of the dose the phone widget names in this
    /// moment. `nil` when it names none and from an older phone build.
    public let nextDoseID: String?
    /// #366 — what the watch widgets can be set to, and the next day's
    /// doses. `nil` from an older phone build.
    public internal(set) var extras: WatchSnapshotExtras?
    /// The zone of the profile (HealthLog #2279), so wrist and phone name a
    /// dose by the same time. `nil` from an older phone build: the watch then
    /// shows its own clock, as before.
    public let timeZoneIdentifier: String?

    public init(
        doses: [Dose],
        scheduledCount: Int,
        takenCount: Int,
        recentMoodScore: Int?,
        moodCountToday: Int = 0,
        signedIn: Bool,
        healthScore: HealthScoreGlance? = nil,
        latestMeasurement: LatestMeasurement? = nil,
        glucoseUnit: WatchGlucoseUnit = .mgdL,
        weightUnit: WatchWeightUnit = .kg,
        bloodPressureUnit: WatchBloodPressureUnit = .mmHg,
        snoozeMinutes: Int = 30,
        generatedAt: Date,
        dosesAsOf: Date? = nil,
        ownerHash: String? = nil,
        nextDoseID: String? = nil,
        extras: WatchSnapshotExtras? = nil,
        timeZoneIdentifier: String? = nil
    ) {
        self.timeZoneIdentifier = timeZoneIdentifier
        self.extras = extras
        self.nextDoseID = nextDoseID
        self.ownerHash = ownerHash
        self.dosesAsOf = dosesAsOf
        self.doses = doses
        self.scheduledCount = scheduledCount
        self.takenCount = takenCount
        self.recentMoodScore = recentMoodScore
        self.moodCountToday = moodCountToday
        self.signedIn = signedIn
        self.healthScore = healthScore
        self.latestMeasurement = latestMeasurement
        self.glucoseUnit = glucoseUnit
        self.weightUnit = weightUnit
        self.bloodPressureUnit = bloodPressureUnit
        self.snoozeMinutes = snoozeMinutes
        self.generatedAt = generatedAt
    }

    /// Decode tolerant of an older/partial blob so a snapshot written by a
    /// future-or-past build still reads (the watch then shows its empty
    /// state rather than failing to update).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        doses = try c.decodeIfPresent([Dose].self, forKey: .doses) ?? []
        scheduledCount = try c.decodeIfPresent(Int.self, forKey: .scheduledCount) ?? 0
        takenCount = try c.decodeIfPresent(Int.self, forKey: .takenCount) ?? 0
        recentMoodScore = try c.decodeIfPresent(Int.self, forKey: .recentMoodScore)
        moodCountToday = try c.decodeIfPresent(Int.self, forKey: .moodCountToday) ?? 0
        // Back/forward compat: prefer the new `canLog`, fall back to the
        // historical `signedIn` key so a blob from either build still reads.
        signedIn = try c.decodeIfPresent(Bool.self, forKey: .canLog)
            ?? c.decodeIfPresent(Bool.self, forKey: .signedIn)
            ?? false
        healthScore = try c.decodeIfPresent(HealthScoreGlance.self, forKey: .healthScore)
        latestMeasurement = try c.decodeIfPresent(LatestMeasurement.self, forKey: .latestMeasurement)
        // Absent (older phone) or a unit this build does not know:
        // mg/dL, the unit every earlier wrist entered in.
        glucoseUnit = (try? c.decodeIfPresent(String.self, forKey: .glucoseUnit))
            .flatMap { $0 }
            .flatMap(WatchGlucoseUnit.init(rawValue:)) ?? .mgdL
        weightUnit = (try? c.decodeIfPresent(String.self, forKey: .weightUnit))
            .flatMap { $0 }
            .flatMap(WatchWeightUnit.init(rawValue:)) ?? .kg
        bloodPressureUnit = (try? c.decodeIfPresent(String.self, forKey: .bloodPressureUnit))
            .flatMap { $0 }
            .flatMap(WatchBloodPressureUnit.init(rawValue:)) ?? .mmHg
        snoozeMinutes = (try? c.decodeIfPresent(Int.self, forKey: .snoozeMinutes)).flatMap { $0 }
            .flatMap { (5 ... 240).contains($0) ? $0 : nil } ?? 30
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? .distantPast
        dosesAsOf = (try? c.decodeIfPresent(Date.self, forKey: .dosesAsOf)).flatMap { $0 }
        ownerHash = (try? c.decodeIfPresent(String.self, forKey: .ownerHash)).flatMap { $0 }
        nextDoseID = (try? c.decodeIfPresent(String.self, forKey: .nextDoseID)).flatMap { $0 }
        extras = (try? c.decodeIfPresent(WatchSnapshotExtras.self, forKey: .extras)).flatMap { $0 }
        timeZoneIdentifier = (try? c.decodeIfPresent(String.self, forKey: .timeZoneIdentifier)).flatMap { $0 }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(doses, forKey: .doses)
        try c.encode(scheduledCount, forKey: .scheduledCount)
        try c.encode(takenCount, forKey: .takenCount)
        try c.encodeIfPresent(recentMoodScore, forKey: .recentMoodScore)
        try c.encode(moodCountToday, forKey: .moodCountToday)
        // Emit BOTH keys so an older watch build (reads `signedIn`) and a
        // newer one (reads `canLog`) both work.
        try c.encode(signedIn, forKey: .signedIn)
        try c.encode(signedIn, forKey: .canLog)
        try c.encodeIfPresent(healthScore, forKey: .healthScore)
        try c.encodeIfPresent(latestMeasurement, forKey: .latestMeasurement)
        try c.encode(glucoseUnit, forKey: .glucoseUnit)
        try c.encode(weightUnit, forKey: .weightUnit)
        try c.encode(bloodPressureUnit, forKey: .bloodPressureUnit)
        try c.encode(snoozeMinutes, forKey: .snoozeMinutes)
        try c.encode(generatedAt, forKey: .generatedAt)
        try c.encodeIfPresent(dosesAsOf, forKey: .dosesAsOf)
        try c.encodeIfPresent(ownerHash, forKey: .ownerHash)
        try c.encodeIfPresent(nextDoseID, forKey: .nextDoseID)
        try c.encodeIfPresent(extras, forKey: .extras)
        try c.encodeIfPresent(timeZoneIdentifier, forKey: .timeZoneIdentifier)
    }

    private enum CodingKeys: String, CodingKey {
        case doses, scheduledCount, takenCount, recentMoodScore, moodCountToday, signedIn, canLog
        case healthScore, latestMeasurement, glucoseUnit, weightUnit, bloodPressureUnit, snoozeMinutes, generatedAt, dosesAsOf, ownerHash,
             nextDoseID, extras, timeZoneIdentifier
    }

    /// Fraction taken, clamped `0...1`. A day with no scheduled doses reads
    /// as complete (1.0) so the watch ring isn't an alarming empty circle.
    public var complianceFraction: Double {
        guard scheduledCount > 0 else { return 1 }
        return max(0, min(1, Double(takenCount) / Double(scheduledCount)))
    }

    /// **Privacy H4** — `true` when this snapshot carries no PHI:
    /// no doses, no schedule/taken counts, no mood, no score, no measurement, and
    /// the write path is closed (`!signedIn`). The phone pushes exactly this
    /// shape (``placeholder``) on logout; the watch treats a cleared snapshot as
    /// "wipe the local `watch-snapshot.json`" so the previous user's data does
    /// not persist at rest on the wrist. `generatedAt` is intentionally ignored
    /// (a cleared snapshot is cleared regardless of when it was minted).
    public var isCleared: Bool {
        doses.isEmpty
            && scheduledCount == 0
            && takenCount == 0
            && recentMoodScore == nil
            && moodCountToday == 0
            && healthScore == nil
            && latestMeasurement == nil
            && extras == nil
            && !signedIn
    }

    /// `true` when this snapshot ends the account `previous` was for: signed
    /// out, or another account. What the wrist remembers of its own taps and
    /// readings belongs to the account that left.
    public func endsAccount(of previous: WatchSnapshot) -> Bool {
        if isCleared { return true }
        guard let before = previous.ownerHash, let now = ownerHash else { return false }
        return before != now
    }

    /// Neutral state before the phone has pushed anything (or signed out).
    public static let placeholder = WatchSnapshot(
        doses: [],
        scheduledCount: 0,
        takenCount: 0,
        recentMoodScore: nil,
        signedIn: false,
        generatedAt: .distantPast
    )
}

/// **Pure count-combine math for the wrist's "N today" mood subhead.**
///
/// The watch keeps an optimistic layer ON TOP of the phone's authoritative
/// `WatchSnapshot.moodCountToday`: each wrist tap is recorded as a `pending`
/// timestamp (the moment the user tapped). The displayed count is the
/// snapshot count PLUS the wrist taps the snapshot does not yet reflect — a
/// **delta**, never a `max`. This is pulled out as a free function (in the
/// shared, Foundation-only contract) so both the watch client AND the test
/// target can exercise it; the client itself isn't reachable from
/// `HealthLogTests`.
///
/// Rules:
///   - A pending tap counts iff it happened AFTER the snapshot was generated
///     (`tapTime > snapshot.generatedAt`). A snapshot generated after the tap
///     is assumed to already include it, so the delta drops to 0 (no
///     double-count of an offline burst the phone has since processed).
///   - This makes day-boundary correct for free: at local midnight the phone
///     pushes a fresh snapshot (`moodCountToday == 0`, newer `generatedAt`).
///     Any taps from the previous evening are older than the new snapshot, so
///     they no longer count → the wrist honestly follows the post-midnight 0.
public enum WatchMoodCount {
    /// The pending taps that a given snapshot does NOT yet reflect — those
    /// whose tap time is strictly newer than the snapshot's `generatedAt`.
    /// Used both to render the count and to prune resolved taps when a fresh
    /// snapshot lands (call with the new snapshot, keep the result).
    public static func unreflectedTaps(
        pendingTaps: [Date],
        snapshotGeneratedAt: Date
    ) -> [Date] {
        pendingTaps.filter { $0 > snapshotGeneratedAt }
    }

    /// The number to show in the "N today" subhead: the snapshot's
    /// authoritative count plus the wrist taps it doesn't yet reflect.
    public static func displayedCount(
        snapshotCount: Int,
        pendingTaps: [Date],
        snapshotGeneratedAt: Date
    ) -> Int {
        let delta = unreflectedTaps(pendingTaps: pendingTaps, snapshotGeneratedAt: snapshotGeneratedAt).count
        return max(0, snapshotCount) + delta
    }
}

/// **Complication deep-link targets.**
///
/// The watch-face complications carry a `healthlog://…` `widgetURL`; tapping one
/// opens the WATCH app (never the phone) to the matching task. Resolution lives
/// here in the shared, Foundation-only contract so it's unit-testable without a
/// SwiftUI host — the watch app maps the result onto its `TabView` selection.
public enum WatchDeepLinkTarget: String, Sendable, Equatable {
    case medications
    case mood
    case measure

    /// Map a complication deep link's host onto a wrist tab. Accepts the
    /// canonical hosts plus a couple of synonyms; unknown hosts → `nil`.
    public init?(url: URL) {
        switch url.host {
        case "medications", "nextDose", "healthScore": self = .medications
        case "mood": self = .mood
        case "measure", "measurement", "log": self = .measure
        default: return nil
        }
    }
}

/// What the watch asks the phone to do. Raw payload, no identity — the
/// identity (`id`) lives on the wrapping ``WatchAction`` so the phone can echo
/// it back in a ``WatchAck``.
public enum WatchActionKind: Codable, Sendable, Equatable {
    /// Mark a dose taken / skipped / snoozed. `intakeId` is the derived
    /// intake id from the snapshot's `Dose.id`.
    case markIntake(intakeId: String, status: WatchIntakeStatus, at: Date)
    /// Quick-log a mood (1…5). No note / tags from the watch.
    case logMood(score: Int, at: Date)
    /// Quick-capture a manual measurement at the wrist. `value` is the primary
    /// scalar (weight kg, glucose mg/dL, pulse bpm, or BP systolic) — always the
    /// canonical unit; the wrist converts a pound, kPa or mmol/L entry. `secondary`
    /// carries the BP diastolic and is `nil` for every scalar kind. The phone
    /// bridges `kind` onto `MetricKind` and funnels the value into the SAME
    /// `MeasurementsStore` capture path the app's `MeasureSheet` uses (server
    /// write + Outbox + HK mirror) — no parallel write path.
    ///
    /// `pulse` (#51) is the optional pulse typed after a blood-pressure
    /// reading. The phone files it the way the web and the phone do: a PULSE
    /// row of its own with the reading's time, which the server treats as the
    /// cuff's pulse of that reading. `nil` everywhere else and from an older
    /// watch build (the key is simply absent).
    case logMeasurement(kind: WatchMeasurementKind, value: Double, secondary: Double?, at: Date, pulse: Double? = nil)

    /// The writes a measurement action asks for, the reading first. A blood
    /// pressure with a pulse inside ``WatchMeasurementKind/pulseRange`` adds a
    /// pulse capture; a pulse on any other kind, or out of range, is dropped.
    /// Empty for the non-measurement kinds.
    public var measurementCaptures: [WatchMeasurementCapture] {
        guard case let .logMeasurement(kind, value, secondary, _, pulse) = self else { return [] }
        var captures = [WatchMeasurementCapture(kind: kind, value: value, secondary: secondary)]
        if kind == .bloodPressure, let pulse, WatchMeasurementKind.pulseRange.contains(pulse) {
            captures.append(WatchMeasurementCapture(kind: .pulse, value: pulse))
        }
        return captures
    }
}

/// #366 — the dose an intake action is about, by medication and slot. The
/// id of a dose can change (a placeholder gets the server's row) or leave
/// today's list at midnight; these two stay.
public struct WatchDoseRef: Codable, Sendable, Equatable {
    public let medicationID: String
    public let slot: Date

    public init(medicationID: String, slot: Date) {
        self.medicationID = medicationID
        self.slot = slot
    }
}

/// An action the watch asks the phone to perform. Encoded into a durable
/// `transferUserInfo` payload; the phone bridges it onto the live stores and
/// echoes a ``WatchAck`` back keyed by `id` so the watch can show honest
/// state. `id` is a stable UUID minted on the watch at tap time.
public struct WatchAction: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: WatchActionKind
    /// #9 — the ``WatchSnapshot/ownerHash`` of the snapshot the action was
    /// tapped on. `nil` from an older watch build.
    public let ownerHash: String?
    /// The dose of a ``WatchActionKind/markIntake(intakeId:status:at:)``.
    /// `nil` for everything else and from an older watch build.
    public let dose: WatchDoseRef?

    public init(id: String = UUID().uuidString, kind: WatchActionKind, ownerHash: String? = nil, dose: WatchDoseRef? = nil) {
        self.dose = dose
        self.id = id
        self.kind = kind
        self.ownerHash = ownerHash
    }

    /// Tolerant decode: an action blob from an OLDER watch build has no `id`
    /// and stores the kind's fields at the top level (it WAS the enum). Detect
    /// that shape and synthesise an id so the phone still processes it (it just
    /// can't ack a build that wouldn't understand the ack anyway).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .id),
           let kind = try c.decodeIfPresent(WatchActionKind.self, forKey: .kind)
        {
            self.id = id
            self.kind = kind
        } else {
            // Legacy flat shape — decode the kind from the same container.
            id = UUID().uuidString
            kind = try WatchActionKind(from: decoder)
        }
        ownerHash = (try? c.decodeIfPresent(String.self, forKey: .ownerHash)).flatMap { $0 }
        dose = (try? c.decodeIfPresent(WatchDoseRef.self, forKey: .dose)).flatMap(\.self)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, ownerHash, dose
    }

    /// When the wrist was tapped, whatever the transport took to deliver it.
    public var tappedAt: Date {
        switch kind {
        case let .markIntake(_, _, at), let .logMood(_, at), let .logMeasurement(_, _, _, at, _): at
        }
    }

    /// #365 (F14) — the same write once more after a failure: what was
    /// entered, when it was entered and for which account stay; only the id
    /// is new, because the phone answers a known id from memory.
    public func resent() -> WatchAction {
        WatchAction(kind: kind, ownerHash: ownerHash, dose: dose)
    }

    /// Convenience: a mark-intake action with a fresh id.
    public static func markIntake(intakeId: String, status: WatchIntakeStatus, at: Date) -> WatchAction {
        WatchAction(kind: .markIntake(intakeId: intakeId, status: status, at: at))
    }

    /// Convenience: a log-mood action with a fresh id.
    public static func logMood(score: Int, at: Date) -> WatchAction {
        WatchAction(kind: .logMood(score: score, at: at))
    }

    /// Convenience: a quick-capture measurement action with a fresh id.
    public static func logMeasurement(
        kind: WatchMeasurementKind, value: Double, secondary: Double? = nil, at: Date, pulse: Double? = nil
    ) -> WatchAction {
        WatchAction(kind: .logMeasurement(kind: kind, value: value, secondary: secondary, at: at, pulse: pulse))
    }
}

/// The phone's verdict on a processed ``WatchAction``, sent back to the watch
/// so the wrist shows an HONEST state instead of a blind optimistic check.
public enum WatchAckOutcome: String, Codable, Sendable, Equatable {
    /// The write landed on the server (or local mirror) — fully done.
    case saved
    /// The phone couldn't reach the server but the write is durably queued in
    /// the Outbox and will sync — show "Saved, will sync."
    case queued
    /// The phone couldn't accept the write at all (e.g. not signed in) — show
    /// "Couldn't save."
    case failed

    /// #51 — the wrist's answer for a reading plus its optional pulse. The
    /// reading decides: failed stays failed and a queued pulse turns a saved
    /// reading into "will sync". A failed pulse leaves the reading's answer,
    /// because a retry would write the landed reading a second time.
    public static func combined(reading: WatchAckOutcome, pulse: WatchAckOutcome?) -> WatchAckOutcome {
        guard reading != .failed, let pulse else { return reading }
        return pulse == .queued ? .queued : reading
    }
}

/// A tiny phone→watch acknowledgement for one action `id`. Durable
/// (`transferUserInfo`) so it survives an unreachable watch.
public struct WatchAck: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let outcome: WatchAckOutcome
    public let at: Date

    public init(id: String, outcome: WatchAckOutcome, at: Date = .now) {
        self.id = id
        self.outcome = outcome
        self.at = at
    }
}

// MARK: - Transport

/// Plist-safe encode/decode for WatchConnectivity dictionaries. WC payloads
/// must be property-list types, so each side wraps a single JSON `Data`
/// blob (which IS plist-safe) under a stable key. Both targets use these
/// helpers so the wire format is one piece of code.
public enum WatchTransport {
    public static let snapshotKey = "hl.snapshot"
    public static let actionKey = "hl.action"
    public static let ackKey = "hl.ack"
    /// #366 — the watch app was opened and asks the phone to load. It
    /// carries no action and no value; an older phone reads past it.
    public static let refreshKey = "hl.refresh"

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Returns `[String: Data]` (Sendable) rather than `[String: Any]` so the
    /// payload can be captured into a `sendMessage` error handler / `Task`
    /// under Swift 6 strict concurrency. `[String: Data]` converts implicitly
    /// to the `[String: Any]` the WatchConnectivity APIs accept.
    public static func encode(snapshot: WatchSnapshot) -> [String: Data] {
        guard let data = try? encoder.encode(snapshot) else { return [:] }
        return [snapshotKey: data]
    }

    public static func decodeSnapshot(_ dict: [String: Any]) -> WatchSnapshot? {
        guard let data = dict[snapshotKey] as? Data else { return nil }
        return try? decoder.decode(WatchSnapshot.self, from: data)
    }

    public static func encode(action: WatchAction) -> [String: Data] {
        guard let data = try? encoder.encode(action) else { return [:] }
        return [actionKey: data]
    }

    public static func decodeAction(_ dict: [String: Any]) -> WatchAction? {
        guard let data = dict[actionKey] as? Data else { return nil }
        return try? decoder.decode(WatchAction.self, from: data)
    }

    public static func refreshRequest() -> [String: Data] {
        [refreshKey: Data("1".utf8)]
    }

    public static func isRefreshRequest(_ dict: [String: Any]) -> Bool {
        dict[refreshKey] != nil
    }

    public static func encode(ack: WatchAck) -> [String: Data] {
        guard let data = try? encoder.encode(ack) else { return [:] }
        return [ackKey: data]
    }

    public static func decodeAck(_ dict: [String: Any]) -> WatchAck? {
        guard let data = dict[ackKey] as? Data else { return nil }
        return try? decoder.decode(WatchAck.self, from: data)
    }
}
