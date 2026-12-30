import Foundation

// Read-side nutrient DTOs (server v1.28 `GET /api/nutrients`, v1.29
// `GET /api/nutrients/daily` + `POST /api/nutrients/water`, GH iOS #48).
//
// The write path (`POST /api/nutrients/batch`) lives in `NutrientBatchDTO.swift`;
// this file is the LEZE-/Anzeige-Seite the app was missing — the daily totals
// the server holds, the per-nutrient day-series + its resolved EFSA reference,
// and the manual water quick-add.
//
// **Tolerant by design.** Every shape decodes defensively (`decodeIfPresent`
// with sane defaults, an unknown catalog code skips its row instead of failing
// the whole list, a malformed reference nils instead of throwing) so a forward-
// compatible server addition or a partially-populated payload never blanks the
// screen. Units ride the wire per-nutrient (`mg` | `ug` | `ml`) and are NEVER
// hardcoded on the read path — the row's own `unit` is authoritative.

// MARK: - Overview (`GET /api/nutrients?days=N`)

/// One per-nutrient row of the window summary: the latest synced day + its total
/// and how many days inside the window carried data. Catalog order, one row per
/// nutrient WITH data (the server omits empty nutrients).
public struct NutrientOverviewRowDTO: Codable, Sendable, Equatable, Identifiable {
    public let nutrient: NutrientCode
    /// **The raw server catalogue code, verbatim.**
    ///
    /// For a nameable code this is just ``nutrient``'s raw value. For a code
    /// this build cannot name it is the ONLY thing that distinguishes the row:
    /// ``NutrientCode/unknown`` is a bucket two different nutrients could share,
    /// so the raw string is the row's list identity. It is never its label.
    public let rawNutrient: String
    /// Canonical wire unit for this nutrient (`mg` | `ug` | `ml`) — read from the
    /// wire, not the client catalog, so a server unit change never desyncs.
    public let unit: String
    /// `yyyy-MM-dd` (user local timezone) of the most recent day carrying data.
    public let latestDay: String
    /// The latest day's cumulative-sum total in `unit`.
    public let latestAmount: Double
    /// Count of distinct days inside the window carrying data (≥ 1).
    public let daysWithData: Int
    /// SUPP (v1.43): `latestAmount` split by source, the nutrient's upper
    /// intake level and the server's verdict on the latest day. `nil` from an
    /// older server. See `NutrientSources.swift`.
    public let latestBySource: NutrientAmountBySource?
    public let upperLimit: NutrientUpperLimit?
    public let latestAboveUpperLimit: Bool?
    /// The nutrient's name in the answer's language (server 1.51); stands
    /// for a code this build cannot name.
    public let label: String?

    /// The row's name: the app's own, else the server's, else the code as
    /// words. The row is what the person ate or took, so it always stays.
    public var displayName: String {
        NutrientDisplay.name(for: nutrient, label: label, rawCode: rawNutrient) ?? ServerName.readable(rawNutrient)
    }

    /// Keyed on the RAW code, not the case: two rows carrying two
    /// different unnameable codes are two rows, and a `ForEach` over the case
    /// would have collapsed them onto one id.
    public var id: String {
        rawNutrient
    }

    public init(
        nutrient: NutrientCode,
        unit: String,
        latestDay: String,
        latestAmount: Double,
        daysWithData: Int,
        rawNutrient: String? = nil,
        latestBySource: NutrientAmountBySource? = nil,
        upperLimit: NutrientUpperLimit? = nil,
        latestAboveUpperLimit: Bool? = nil,
        label: String? = nil
    ) {
        self.nutrient = nutrient
        self.rawNutrient = rawNutrient ?? nutrient.rawValue
        self.unit = unit
        self.latestDay = latestDay
        self.latestAmount = latestAmount
        self.daysWithData = daysWithData
        self.latestBySource = latestBySource
        self.upperLimit = upperLimit
        self.latestAboveUpperLimit = latestAboveUpperLimit
        self.label = label
    }

    private enum CodingKeys: String, CodingKey {
        case nutrient, unit, latestDay, latestAmount, daysWithData
        case latestBySource, upperLimit, latestAboveUpperLimit, label
    }

    /// The raw code is decoded first and kept; the case is
    /// resolved from it. A code this build cannot name lands on
    /// ``NutrientCode/unknown`` and the row survives with the server's
    /// ``label``, if it sent one.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .nutrient)
        rawNutrient = raw
        nutrient = NutrientCode(tolerant: raw)
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        latestDay = try c.decodeIfPresent(String.self, forKey: .latestDay) ?? ""
        latestAmount = try c.decodeIfPresent(Double.self, forKey: .latestAmount) ?? 0
        daysWithData = try c.decodeIfPresent(Int.self, forKey: .daysWithData) ?? 0
        latestBySource = (try? c.decodeIfPresent(NutrientAmountBySource.self, forKey: .latestBySource)).flatMap { $0 }
        upperLimit = (try? c.decodeIfPresent(NutrientUpperLimit.self, forKey: .upperLimit)).flatMap { $0 }
        latestAboveUpperLimit = (try? c.decodeIfPresent(Bool.self, forKey: .latestAboveUpperLimit)).flatMap { $0 }
        label = (try? c.decodeIfPresent(String.self, forKey: .label)).flatMap { $0 }
    }

    /// Writes the RAW code back, never the case.
    ///
    /// This shape is re-encoded into the SWR cache, so a synthesized encode
    /// would have hit ``NutrientCode``'s sentinel refusal and failed the cache
    /// write for the whole page. Writing the raw string keeps the round-trip
    /// honest instead: the cache stores what the server sent, and reading it
    /// back resolves to ``NutrientCode/unknown`` again.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rawNutrient, forKey: .nutrient)
        try c.encode(unit, forKey: .unit)
        try c.encode(latestDay, forKey: .latestDay)
        try c.encode(latestAmount, forKey: .latestAmount)
        try c.encode(daysWithData, forKey: .daysWithData)
        try c.encodeIfPresent(latestBySource, forKey: .latestBySource)
        try c.encodeIfPresent(upperLimit, forKey: .upperLimit)
        try c.encodeIfPresent(latestAboveUpperLimit, forKey: .latestAboveUpperLimit)
        try c.encodeIfPresent(label, forKey: .label)
    }
}

/// `GET /api/nutrients` window summary — `windowDays` + the per-nutrient rows.
/// The `nutrients` array decodes LOSSILY: a row whose nutrient code is unknown
/// to this build (a forward-compat server addition) is skipped, never fatal.
public struct NutrientOverviewDTO: Codable, Sendable, Equatable {
    public let windowDays: Int
    public let nutrients: [NutrientOverviewRowDTO]

    public init(windowDays: Int, nutrients: [NutrientOverviewRowDTO]) {
        self.windowDays = windowDays
        self.nutrients = nutrients
    }

    private enum CodingKeys: String, CodingKey {
        case windowDays, nutrients
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        windowDays = try c.decodeIfPresent(Int.self, forKey: .windowDays) ?? 0
        let lossy = try c.decodeIfPresent([LossyNutrientRow].self, forKey: .nutrients) ?? []
        nutrients = lossy.compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(windowDays, forKey: .windowDays)
        try c.encode(nutrients, forKey: .nutrients)
    }
}

/// One array element that consumes exactly one row and NEVER throws — an
/// un-decodable row (unknown code / wrong shape) yields `nil` so a single bad
/// entry cannot fail the whole list decode.
private struct LossyNutrientRow: Decodable {
    let value: NutrientOverviewRowDTO?
    init(from decoder: Decoder) {
        value = try? NutrientOverviewRowDTO(from: decoder)
    }
}

// MARK: - EFSA reference (`GET /api/nutrients/daily` → `reference`)

/// The EFSA value kind the server resolved (named in Coach prose later).
public enum NutrientReferenceKind: String, Codable, Sendable, Equatable, TolerantServerEnum {
    /// Population Reference Intake.
    case pri = "PRI"
    /// Adequate Intake.
    case ai = "AI"
    /// Safe-level ceiling (caffeine).
    case safeLevel
    /// An EFSA value kind this build does not know. The kind only
    /// NAMES the value in the headline; the value, its direction and the
    /// citation still hold, so the reference is kept and shown without a name
    /// instead of vanishing with the whole reference line.
    case unknown

    public static let unknownFallback = NutrientReferenceKind.unknown
    public static let wireVocabulary: StaticString = "nutrient reference kind"
}

/// Whether the reference is a target intake or a do-not-exceed ceiling.
public enum NutrientReferenceDirection: String, Codable, Sendable, Equatable {
    case target
    case upperGuidance
}

/// The EFSA reference resolved against the caller's profile sex (server-side,
/// `null` when the profile has no sex on file — never guessed). `value` is in
/// the series' `unit`.
public struct NutrientReferenceDTO: Codable, Sendable, Equatable {
    public let kind: NutrientReferenceKind
    public let direction: NutrientReferenceDirection
    public let value: Double
    /// Citation, shown verbatim (e.g. "EFSA DRV 2015 (retinol equivalents, adults)").
    public let source: String

    public init(
        kind: NutrientReferenceKind,
        direction: NutrientReferenceDirection,
        value: Double,
        source: String
    ) {
        self.kind = kind
        self.direction = direction
        self.value = value
        self.source = source
    }
}

// MARK: - Personal targets (`GET` / `PATCH /api/nutrients/targets`, v1.48)

/// Whether a personal target is an amount to reach or one to stay under.
public enum NutrientTargetDirection: String, Codable, Sendable, Equatable, CaseIterable {
    case target
    case limit
}

/// The target a person set for one nutrient, in the code's canonical unit
/// (#182 A2). There are no defaults: a code without one is absent.
public struct NutrientPersonalTarget: Codable, Sendable, Equatable {
    public let value: Double
    public let direction: NutrientTargetDirection

    public init(value: Double, direction: NutrientTargetDirection) {
        self.value = value
        self.direction = direction
    }
}

/// `GET /api/nutrients/targets` and the PATCH echo: `{ targets: { code: … } }`.
/// Keyed by the RAW code; an entry this build cannot read is left out, the
/// rest stays.
public struct NutrientTargetsDTO: Decodable, Sendable, Equatable {
    public let targets: [String: NutrientPersonalTarget]

    public init(targets: [String: NutrientPersonalTarget]) {
        self.targets = targets
    }

    private enum CodingKeys: String, CodingKey { case targets }

    private struct Lossy: Decodable {
        let value: NutrientPersonalTarget?
        init(from decoder: Decoder) {
            value = try? NutrientPersonalTarget(from: decoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rows = (try? c.decodeIfPresent([String: Lossy].self, forKey: .targets)).flatMap { $0 } ?? [:]
        targets = rows.compactMapValues(\.value)
    }
}

/// `PATCH /api/nutrients/targets` body. A code mapped to `nil` clears its
/// target (sent as JSON `null`); codes left out stay as they are.
public struct NutrientTargetsPatchDTO: Encodable, Sendable, Equatable {
    public let targets: [String: NutrientPersonalTarget?]

    public init(targets: [String: NutrientPersonalTarget?]) {
        self.targets = targets
    }

    private struct CodeKey: CodingKey {
        let stringValue: String
        var intValue: Int? {
            nil
        }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    private enum CodingKeys: String, CodingKey { case targets }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        var rows = c.nestedContainer(keyedBy: CodeKey.self, forKey: .targets)
        for (code, target) in targets {
            if let target {
                try rows.encode(target, forKey: CodeKey(stringValue: code))
            } else {
                try rows.encodeNil(forKey: CodeKey(stringValue: code))
            }
        }
    }
}

// MARK: - Daily series (`GET /api/nutrients/daily?nutrient=<code>&days=N`)

/// One calendar day in the dense series — `amount` is `0` for a day with no data.
public struct NutrientDayPointDTO: Codable, Sendable, Equatable, Identifiable {
    public let day: String
    public let amount: Double
    /// SUPP (v1.43): the day's amount split by source and the server's verdict
    /// against the upper limit; `nil` from an older server.
    public let bySource: NutrientAmountBySource?
    public let aboveUpperLimit: Bool?

    public var id: String {
        day
    }

    public init(day: String, amount: Double, bySource: NutrientAmountBySource? = nil, aboveUpperLimit: Bool? = nil) {
        self.day = day
        self.amount = amount
        self.bySource = bySource
        self.aboveUpperLimit = aboveUpperLimit
    }

    private enum CodingKeys: String, CodingKey { case day, amount, bySource, aboveUpperLimit }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        bySource = (try? c.decodeIfPresent(NutrientAmountBySource.self, forKey: .bySource)).flatMap { $0 }
        aboveUpperLimit = (try? c.decodeIfPresent(Bool.self, forKey: .aboveUpperLimit)).flatMap { $0 }
    }
}

/// `GET /api/nutrients/daily` — a dense per-day series for ONE nutrient plus its
/// resolved EFSA `reference` (or `nil` when the profile sex is unknown). A
/// malformed reference nils rather than failing the whole decode.
public struct NutrientDailySeriesDTO: Codable, Sendable, Equatable {
    public let nutrient: NutrientCode
    /// See ``NutrientOverviewRowDTO/rawNutrient``.
    public let rawNutrient: String
    public let unit: String
    public let windowDays: Int
    public let days: [NutrientDayPointDTO]
    public let reference: NutrientReferenceDTO?
    /// SUPP (v1.43): the nutrient's upper intake level; `nil` without one or
    /// from an older server.
    public let upperLimit: NutrientUpperLimit?
    /// #182 A2 (v1.48): the target the person set for this nutrient; the
    /// chart prefers it over ``reference``. `nil` without one or from an
    /// older server.
    public let personalTarget: NutrientPersonalTarget?

    public init(
        nutrient: NutrientCode,
        unit: String,
        windowDays: Int,
        days: [NutrientDayPointDTO],
        reference: NutrientReferenceDTO?,
        rawNutrient: String? = nil,
        upperLimit: NutrientUpperLimit? = nil,
        personalTarget: NutrientPersonalTarget? = nil
    ) {
        self.nutrient = nutrient
        self.rawNutrient = rawNutrient ?? nutrient.rawValue
        self.unit = unit
        self.windowDays = windowDays
        self.days = days
        self.reference = reference
        self.upperLimit = upperLimit
        self.personalTarget = personalTarget
    }

    private enum CodingKeys: String, CodingKey {
        case nutrient, unit, windowDays, days, reference, upperLimit, personalTarget
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // No lossy wrapper exists on this shape at all, so an
        // unnameable code used to fail the WHOLE series response.
        let raw = try c.decode(String.self, forKey: .nutrient)
        rawNutrient = raw
        nutrient = NutrientCode(tolerant: raw)
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        windowDays = try c.decodeIfPresent(Int.self, forKey: .windowDays) ?? 0
        days = try c.decodeIfPresent([NutrientDayPointDTO].self, forKey: .days) ?? []
        // An unknown kind decodes to `.unknown` and keeps the line. An
        // unknown direction still nils the reference: target vs. ceiling is a
        // claim, and guessing it would colour the progress wrongly.
        reference = (try? c.decodeIfPresent(NutrientReferenceDTO.self, forKey: .reference)).flatMap { $0 }
        upperLimit = (try? c.decodeIfPresent(NutrientUpperLimit.self, forKey: .upperLimit)).flatMap { $0 }
        personalTarget = (try? c.decodeIfPresent(NutrientPersonalTarget.self, forKey: .personalTarget)).flatMap { $0 }
    }

    /// The same series with another personal target, for the moment between
    /// a saved target and the next read.
    public func withPersonalTarget(_ target: NutrientPersonalTarget?) -> NutrientDailySeriesDTO {
        NutrientDailySeriesDTO(
            nutrient: nutrient,
            unit: unit,
            windowDays: windowDays,
            days: days,
            reference: reference,
            rawNutrient: rawNutrient,
            upperLimit: upperLimit,
            personalTarget: target
        )
    }

    /// Writes the RAW code back; see
    /// ``NutrientOverviewRowDTO/encode(to:)``.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rawNutrient, forKey: .nutrient)
        try c.encode(unit, forKey: .unit)
        try c.encode(windowDays, forKey: .windowDays)
        try c.encode(days, forKey: .days)
        try c.encodeIfPresent(reference, forKey: .reference)
        try c.encodeIfPresent(upperLimit, forKey: .upperLimit)
        try c.encodeIfPresent(personalTarget, forKey: .personalTarget)
    }

    /// The latest day carrying data (highest non-empty `day`), or `nil` when the
    /// whole window is empty — the value the reference progress compares against.
    public var latestNonEmptyDay: NutrientDayPointDTO? {
        days.filter { $0.amount > 0 }.max { $0.day < $1.day }
    }
}

// MARK: - Water quick-add (`POST /api/nutrients/water`)

/// `add` increments today's MANUAL water total (quick-add chips); `set`
/// overwrites it (the "edit today's total" path).
public enum NutrientWaterWriteMode: String, Codable, Sendable, Equatable {
    case add
    case set
}

/// `POST /api/nutrients/water` body. Water only. `day` omitted → server uses the
/// caller's current local day. `Codable` (not just `Encodable`) so the outbox
/// payload round-trips and tests can decode the sent body.
public struct NutrientWaterWriteRequestDTO: Codable, Sendable, Equatable {
    public let amountMl: Double
    public let mode: NutrientWaterWriteMode
    public let day: String?

    public init(amountMl: Double, mode: NutrientWaterWriteMode, day: String? = nil) {
        self.amountMl = amountMl
        self.mode = mode
        self.day = day
    }
}

/// The MANUAL water row after the add/set write. `nutrient` is const `"water"`
/// and `source` const `"MANUAL"` — decoded as plain strings (tolerant).
public struct NutrientWaterWriteResponseDTO: Codable, Sendable, Equatable {
    public let day: String
    public let nutrient: String
    public let source: String
    public let amount: Double
    public let unit: String

    public init(day: String, nutrient: String, source: String, amount: Double, unit: String) {
        self.day = day
        self.nutrient = nutrient
        self.source = source
        self.amount = amount
        self.unit = unit
    }

    private enum CodingKeys: String, CodingKey {
        case day, nutrient, source, amount, unit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        nutrient = try c.decodeIfPresent(String.self, forKey: .nutrient) ?? "water"
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "MANUAL"
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? "ml"
    }
}
