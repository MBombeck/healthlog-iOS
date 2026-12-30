import Foundation

/// One fact a document states, as the review shows it: what was read, what the
/// person made of it, and their decision.
///
/// Nothing is decided in silence. A rejected fact is gone for good and a
/// fully decided document cannot be read again, so leaving a fact open is a
/// choice of its own and never means "discard". Only a lab value that was
/// read clearly starts on "take over"; a diagnosis and a medication always
/// start open, as does everything the reader was unsure about or could not
/// place in the document, and a value that is kept already.
struct DocumentFactDraft: Identifiable, Equatable {
    enum Decision: CaseIterable {
        case approve
        case reject
        case later
    }

    /// What the person can correct. Texts, because a half-typed "7," has to
    /// survive the next keystroke.
    struct Fields: Equatable {
        /// The lab value, the condition or the medication.
        var name = ""
        var resultType = LabResultType.numeric
        var value = ""
        var valueText = ""
        var unit = ""
        var noUnit = false
        var dose = ""
        /// The picker's day (UTC midnight, as the wire names it).
        var day = Date.distantPast
        /// The marker a lab value goes to; `nil` for the name on the document.
        var biomarkerId: String?
    }

    /// Why a fact taken over is still here.
    enum Failure: Equatable {
        case unitRequired
        case unitMismatch
        case unknownMarker
        case notSaved

        /// The server's `failed[].reason`.
        init(reason: String) {
            switch reason {
            case "observation.unitRequired": self = .unitRequired
            case "observation.unitMismatch": self = .unitMismatch
            case "observation.unknownBiomarker": self = .unknownMarker
            default: self = .notSaved
            }
        }

        var message: String {
            switch self {
            case .unitRequired: String(localized: "documents.review.failUnitRequired")
            case .unitMismatch: String(localized: "documents.review.failUnitMismatch")
            case .unknownMarker: String(localized: "documents.review.failUnknownMarker")
            case .notSaved: String(localized: "documents.review.failGeneric")
            }
        }
    }

    /// The fact as the server holds it.
    private(set) var fact: ExtractedFact
    /// The fields as the server holds them.
    private(set) var read: Fields
    /// The reader was unsure, its marker belongs to another sample, or no
    /// words of the document stand behind the value.
    let needsCheck: Bool
    private(set) var initialDecision: Decision
    /// The day shown for a fact that states none.
    private let fallbackDay: Date
    /// The server files an undated lab value under the document's day.
    private let filesUndatedByDocument: Bool
    var fields: Fields
    var decision: Decision
    /// The person opened the fields.
    var isEditing = false
    var failure: Failure?

    var id: String {
        fact.id
    }

    /// - Parameters:
    ///   - documentDay: the day the server files a lab value under that states
    ///     none of its own (`reportDate`, else `documentDate`).
    ///   - mixesSamples: the marker the server found is of another sample
    ///     than the name on the document (urine, blood).
    ///   - filesUndatedByDocument: `false` on a server that would file an
    ///     undated value under the day of the confirm.
    init(
        fact: ExtractedFact,
        documentDay: String?,
        mixesSamples: Bool = false,
        filesUndatedByDocument: Bool = true,
        today: Date = .now
    ) {
        self.fact = fact
        self.filesUndatedByDocument = filesUndatedByDocument
        // A condition without a day of its own starts today on the server; a
        // lab value belongs to the report's day.
        let reportDay = fact.factType == .observation ? documentDay.flatMap(DocumentDetailScreen.parseDay) : nil
        fallbackDay = reportDay ?? DocumentDetailScreen.pickerDay(forLocal: today)
        let read = Self.fields(of: fact, fallbackDay: fallbackDay)
        self.read = read
        fields = read
        needsCheck = fact.needsReview || mixesSamples || fact.provenance?.anchored != true
        let isClear = fact.factType == .observation && !needsCheck && Self.missing(in: read, of: fact.factType) == nil
        initialDecision = isClear ? .approve : .later
        decision = initialDecision
    }

    /// The value is kept already: taking it over again is for the person to
    /// say, never the start.
    mutating func startOpen() {
        initialDecision = .later
        decision = .later
    }

    /// The fact as the server now holds it, after a correction went through or
    /// the document was read again. What the person entered and decided stays,
    /// and the next correction is measured against what the server has.
    mutating func rebase(on fact: ExtractedFact) {
        self.fact = fact
        read = Self.fields(of: fact, fallbackDay: fallbackDay)
        if fields.biomarkerId == nil { fields.biomarkerId = read.biomarkerId }
    }

    /// The lab value as the lists know it, on the day and under the marker
    /// shown here.
    var readingKey: LabReadingKey {
        LabReadingKey(markerId: fields.biomarkerId, name: fields.name, day: DocumentDetailScreen.formatDay(fields.day))
    }

    /// Whether the person changed anything here.
    var isTouched: Bool {
        fields != read || decision != initialDecision
    }

    /// The fields stand open: asked for, or needed before the fact can go.
    var showsFields: Bool {
        isEditing || (decision == .approve && (needsCheck || failure != nil || missing != nil))
    }

    // MARK: - What is missing

    enum Missing: Equatable {
        case content
        case unit
    }

    /// What a fact still needs before it can be taken over.
    var missing: Missing? {
        Self.missing(in: fields, of: fact.factType)
    }

    private static func missing(in fields: Fields, of type: ExtractedFactType) -> Missing? {
        guard !fields.name.trimmed.isEmpty else { return .content }
        guard type == .observation else { return nil }
        switch fields.resultType {
        case .numeric:
            guard LocaleDecimalParser.parse(fields.value) != nil else { return .content }
            return LabUnit.wire(typed: fields.unit, noUnit: fields.noUnit) == nil ? .unit : nil
        case .qualitative:
            return fields.valueText.trimmed.isEmpty ? .content : nil
        }
    }

    // MARK: - Out

    /// The payload that corrects the fact, `nil` where it stands as read. An
    /// unsure fact is always sent: that is how the person vouches for it, and
    /// the server refuses it otherwise.
    ///
    /// Only what changed is written over the fact's own payload, so a code or
    /// a range the review does not show is kept, and a number that was not
    /// touched keeps every digit.
    ///
    /// The day that stood on the screen is the day that is saved: a fact that
    /// states none is sent with it wherever something is sent, and on a server
    /// that would file it under today it is sent for that alone.
    var correction: [String: HLJSONValue]? {
        var target = fields
        target.biomarkerId = read.biomarkerId
        let statesDay = Self.statedDay(of: fact) != nil
        let needsDay = fact.factType == .observation && !statesDay && !filesUndatedByDocument
        guard fact.needsReview || needsDay || target != read else { return nil }
        var data = fact.data
        data["factType"] = .string(fact.factType.rawValue)
        if fields.name != read.name {
            data[Self.nameKey(fact.factType)] = .string(fields.name.trimmed)
        }
        if fields.day != read.day || !statesDay, let key = Self.dayKey(fact.factType) {
            data[key] = .string(DocumentDetailScreen.formatDay(fields.day))
        }
        if fact.factType == .medicationStatement, fields.dose != read.dose {
            data["dose"] = fields.dose.trimmed.isEmpty ? .null : .string(fields.dose.trimmed)
        }
        if fact.factType == .observation {
            correctResult(in: &data)
        }
        return data
    }

    /// Number or words, never both: the server takes only one of them.
    private func correctResult(in data: inout [String: HLJSONValue]) {
        switch fields.resultType {
        case .numeric:
            if fields.value != read.value || fields.resultType != read.resultType {
                data["value"] = LocaleDecimalParser.parse(fields.value).map(HLJSONValue.number) ?? .null
            }
            data["valueText"] = .null
        case .qualitative:
            data["value"] = .null
            data["valueText"] = .string(fields.valueText.trimmed)
        }
        if fields.unit != read.unit || fields.noUnit != read.noUnit {
            data["unit"] = LabUnit.wire(typed: fields.unit, noUnit: fields.noUnit).map(HLJSONValue.string) ?? .null
        }
    }

    /// The decision for the server; `nil` while the fact is left open.
    /// - Parameter joinsSamples: the chosen marker is of another sample than
    ///   the name on the document.
    func wireDecision(joinsSamples: Bool = false) -> DocumentFactDecision? {
        switch decision {
        case .later:
            return nil
        case .reject:
            return DocumentFactDecision(factId: id, action: .reject)
        case .approve:
            var wire = DocumentFactDecision(factId: id, action: .approve)
            if let chosen = fields.biomarkerId, chosen != fact.biomarkerId {
                wire.biomarkerId = chosen
                // A urine value may go to a blood marker by hand, but its
                // name must not send every later one there.
                wire.rememberAlias = joinsSamples ? false : nil
            }
            return wire
        }
    }

    // MARK: - In

    /// The day the fact names itself, where it is a real one.
    private static func statedDay(of fact: ExtractedFact) -> Date? {
        dayKey(fact.factType).flatMap { fact.data[$0]?.stringValue }.flatMap(DocumentDetailScreen.parseDay)
    }

    private static func fields(of fact: ExtractedFact, fallbackDay: Date) -> Fields {
        var fields = Fields()
        fields.name = fact.summaryLabel ?? ""
        fields.day = statedDay(of: fact) ?? fallbackDay
        fields.dose = fact.data["dose"]?.stringValue ?? ""
        guard fact.factType == .observation else { return fields }
        let unit = fact.data["unit"]?.stringValue
        fields.noUnit = LabUnit.isUnity(unit)
        fields.unit = fields.noUnit ? "" : unit ?? ""
        fields.biomarkerId = fact.biomarkerId
        if let value = fact.data["value"]?.numberValue {
            fields.value = value.formatted(.number.grouping(.never).precision(.fractionLength(0 ... 10)))
        } else if let words = fact.data["valueText"]?.stringValue, !words.isEmpty {
            fields.resultType = .qualitative
            fields.valueText = words
        }
        return fields
    }

    private static func nameKey(_ type: ExtractedFactType) -> String {
        type == .medicationStatement ? "name" : "label"
    }

    /// The day a confirm keeps; a medication is filed without one.
    static func dayKey(_ type: ExtractedFactType) -> String? {
        switch type {
        case .observation: "effectiveDate"
        case .condition: "onsetDate"
        case .medicationStatement, .unknown: nil
        }
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
