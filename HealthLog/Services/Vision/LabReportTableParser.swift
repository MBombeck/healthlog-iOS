import Foundation

/// A table as the document reader found it on a page: rows of cells, top to
/// bottom and left to right, each cell its plain text.
public struct LabReportTable: Sendable, Equatable {
    public var rows: [[String]]

    public init(rows: [[String]]) {
        self.rows = rows
    }
}

/// Reads lab readings from table cells instead of a flattened line
/// (#322).
///
/// The columns are what a line loses: a unit printed with a space, a flag
/// beside the value, a reference column before the unit, a second column with
/// the previous result. When the table has a header row, its words say which
/// column is which; the previous result is never read as the current one.
/// Without a header (a cropped photo) the shape of the cells decides, and a
/// row whose cells ran together goes through ``LabReportParser/parseLine(_:)``.
///
/// Pure like the line parser, and with the same rule: a suggestion for the
/// review screen, never a value that is saved by itself.
public enum LabReportTableParser {
    /// What a column holds.
    enum Column: Equatable {
        case analyte
        case value
        case unit
        case reference
        /// An earlier result. Known so that it is left out.
        case previous
    }

    // MARK: - Public API

    public static func parse(tables: [LabReportTable]) -> [LabScanCandidate] {
        tables.flatMap { parse(table: $0) }
    }

    public static func parse(table: LabReportTable) -> [LabScanCandidate] {
        let rows = table.rows.map { row in row.map(collapsed) }
        // A title or an address row may stand above the header.
        let header = rows.prefix(3).enumerated().lazy
            .compactMap { offset, row in columns(fromHeader: row).map { (offset, $0) } }
            .first
        var section = LabSection.blood
        return rows.enumerated().compactMap { index, row in
            let reading: LabScanCandidate? = if let (headerIndex, columns) = header {
                index > headerIndex ? candidate(row: row, columns: columns) : nil
            } else {
                candidate(shapeOf: row)
            }
            guard let reading else {
                section = heading(row, current: section)
                return nil
            }
            return reading.under(section)
        }
    }

    /// A row with one filled cell is a heading inside the table; so is
    /// "Material" beside its sample.
    private static func heading(_ row: [String], current: LabSection) -> LabSection {
        let filled = row.filter { !$0.isEmpty }
        let namesMaterial = filled.count == 2 && LabSpecimen.isMaterialLabel(filled[0])
        guard filled.count == 1 || namesMaterial else { return current }
        return current.after(filled.joined(separator: " "))
    }

    /// The readings of one page. The table wins when it found at least as many
    /// as the line parser; a page without a table, or with one that was read
    /// badly, keeps the lines.
    public static func readings(tables: [LabReportTable], lines: [String]) -> [LabScanCandidate] {
        let fromTables = parse(tables: tables)
        let fromLines = LabReportParser.parse(lines: lines)
        guard !fromTables.isEmpty, fromTables.count >= fromLines.count else { return fromLines }
        // The heading of a table usually stands above it, outside its cells.
        return zip(fromTables, LabReportParser.sections(of: fromTables.map(\.analyte), in: lines)).map { reading, above in
            reading.section == nil ? reading.under(above) : reading
        }
    }

    // MARK: - Columns

    /// The columns a header row names, by index, or `nil` when the row is no
    /// header. A header has to name the value column and one more.
    static func columns(fromHeader row: [String]) -> [Int: Column]? {
        var columns: [Int: Column] = [:]
        for (index, cell) in row.enumerated() {
            guard let column = column(named: cell), !columns.values.contains(column) else { continue }
            columns[index] = column
        }
        guard columns.values.contains(.value), columns.values.contains(where: { $0 != .value && $0 != .previous }) else {
            return nil
        }
        // The first column is the name even where its title is missing.
        if !columns.values.contains(.analyte), columns[0] == nil { columns[0] = .analyte }
        return columns.values.contains(.analyte) ? columns : nil
    }

    private static func column(named cell: String) -> Column? {
        let folded = LabReportParser.fold(cell)
        // A header word stands alone; a cell with a number is a reading.
        guard !folded.isEmpty, folded.count <= 32, !cell.contains(where: \.isNumber) else { return nil }
        // Order matters: "Vorwert" ends in "wert", "Referenzwerte" too.
        for (column, words) in headerWords where words.contains(where: { folded.contains($0) }) {
            return column
        }
        return nil
    }

    /// Folded header words in German, English, Dutch and Spanish.
    private static let headerWords: [(Column, [String])] = [
        (.previous, ["vorwert", "vorbefund", "vorergebnis", "vorres", "previous", "prior", "vorige", "anterior"]),
        (.reference, ["referen", "norm", "sollwert", "zielbereich"]),
        (.unit, ["einheit", "unit", "eenheid", "unidad", "dimension"]),
        (.value, ["ergebnis", "messwert", "wert", "resultat", "result", "value", "uitslag"]),
        (.analyte, [
            "parameter", "analyse", "analyt", "untersuchung", "messgro", "test", "bepaling", "onderzoek",
            "prueba", "examen", "determinacion", "bezeichnung", "component"
        ])
    ]

    // MARK: - Rows

    /// A row under a known header.
    private static func candidate(row: [String], columns: [Int: Column]) -> LabScanCandidate? {
        func cell(_ column: Column) -> String? {
            columns.first { $0.value == column }.flatMap { $0.key < row.count ? row[$0.key] : nil }
        }
        guard let analyte = cell(.analyte), let value = cell(.value), let reading = Reading(cell: value) else { return nil }
        return candidate(analyte: analyte, reading: reading, unit: cell(.unit), reference: cell(.reference), row: row)
    }

    /// A row without a header: the name first, then the first cell that is a
    /// result, a unit and a range wherever they stand after it.
    private static func candidate(shapeOf row: [String]) -> LabScanCandidate? {
        let joined = row.filter { !$0.isEmpty }.joined(separator: " ")
        guard let nameIndex = row.firstIndex(where: { !$0.isEmpty }), LabReportParser.isPlausibleAnalyte(row[nameIndex]) else {
            return nil
        }
        let rest = Array(row[(nameIndex + 1)...])
        for (index, cell) in rest.enumerated() {
            guard let reading = Reading(cell: cell) else { continue }
            let tail = rest[(index + 1)...]
            return candidate(
                analyte: row[nameIndex],
                reading: reading,
                unit: tail.first { unit(from: $0) != nil },
                reference: tail.first { range(from: $0) != nil },
                row: row
            )
        }
        return LabReportParser.parseLine(joined)
    }

    private static func candidate(
        analyte rawAnalyte: String,
        reading: Reading,
        unit unitCell: String?,
        reference referenceCell: String?,
        row: [String]
    ) -> LabScanCandidate? {
        let analyte = LabReportParser.cleanAnalyte(rawAnalyte)
        guard LabReportParser.isPlausibleAnalyte(analyte),
              !LabReportParser.isHeaderLine(analyte),
              !LabReportParser.containsDate(analyte) else { return nil }
        let unit = unitCell.flatMap { unit(from: $0) } ?? reading.unit
        let range = referenceCell.flatMap { range(from: $0) }
        let rawLine = row.filter { !$0.isEmpty }.joined(separator: " ")
        switch reading.result {
        case let .number(value):
            return LabScanCandidate(
                analyte: analyte,
                value: value,
                unit: unit,
                referenceLow: range?.low,
                referenceHigh: range?.high,
                rawLine: rawLine,
                needsReview: unit == nil
            )
        case let .bound(text):
            // "< 0,01" stays text, as in the line parser.
            return LabScanCandidate(analyte: analyte, valueText: text, unit: unit, rawLine: rawLine, needsReview: true)
        case let .word(text):
            return LabScanCandidate(analyte: analyte, valueText: text, rawLine: rawLine, needsReview: reading.hasRemainder)
        }
    }

    // MARK: - Cells

    /// What a result cell says, or nothing when it holds no single result
    /// (a range, a date, a remark).
    struct Reading: Equatable {
        enum Result: Equatable {
            case number(Double)
            case bound(String)
            case word(String)
        }

        let result: Result
        /// A unit printed in the same cell.
        var unit: String?
        /// Words beyond the result that were not understood.
        var hasRemainder = false

        init?(cell: String) {
            guard !LabReportParser.containsDate(cell) else { return nil }
            let tokens = Self.withoutFlags(cell.split(separator: " ").map(String.init))
            guard let first = tokens.first else { return nil }

            if let bound = LabReportParser.comparatorResult(tokens: tokens, at: 0) {
                let rest = Array(tokens[bound.nextIndex...])
                unit = LabReportTableParser.unit(from: rest.joined(separator: " "))
                guard rest.isEmpty || unit != nil else { return nil }
                result = .bound(bound.text)
                return
            }
            if let word = LabReportParser.qualitativePhrase(tokens, at: 0) {
                result = .word(word)
                hasRemainder = word.split(separator: " ").count < tokens.count
                return
            }
            guard let split = LabReportParser.numericPrefix(of: first),
                  let number = LabReportParser.number(from: split.number) else { return nil }
            let rest = tokens.dropFirst().joined(separator: " ")
            let trailing = LabReportTableParser.unit(from: rest)
            // "3,9 - 5,5" or "12 von 40": more than one value and its unit.
            guard rest.isEmpty || trailing != nil else { return nil }
            result = .number(number)
            unit = split.suffix ?? trailing
        }

        /// Laboratories mark a value outside its range with a letter, an arrow
        /// or a star, before or after it. The mark is no part of the result:
        /// "7,4 H", "* 7,4" and "7,4+" are all 7.4.
        private static func withoutFlags(_ tokens: [String]) -> [String] {
            let marks = CharacterSet(charactersIn: "*↑↓!")
            let words: Set = ["H", "L", "N", "HH", "LL", "+", "++", "-", "--"]
            var kept = tokens.map { $0.trimmingCharacters(in: marks) }.filter { !$0.isEmpty }
            while kept.count > 1, let last = kept.last, words.contains(last) {
                kept.removeLast()
            }
            if kept.count > 1, let first = kept.first, ["H", "L", "HH", "LL"].contains(first) { kept.removeFirst() }
            guard let last = kept.last, last.first?.isNumber == true else { return kept }
            for word in ["HH", "LL", "H", "L", "N", "++", "+"] where last.hasSuffix(word) {
                let bare = String(last.dropLast(word.count))
                if LabReportParser.number(from: bare) != nil {
                    kept[kept.count - 1] = bare
                    break
                }
            }
            return kept
        }
    }

    /// The unit a cell holds. Unlike a line, a cell can be trusted to hold one
    /// unit, so "Mio /µl" and "ml/min /1,73m²" are read whole.
    static func unit(from cell: String) -> String? {
        let bare = cell.trimmingCharacters(in: CharacterSet(charactersIn: " []()"))
        guard !bare.isEmpty, bare.count <= 24, let first = bare.first else { return nil }
        // Counts per volume start with a digit ("10^9/l"), other numbers do not.
        guard !first.isNumber || bare.contains("/") else { return nil }
        let allowed = CharacterSet(charactersIn: "/%‰^*.,\u{B7}°²³ ")
        guard bare.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || allowed.contains($0) }) else { return nil }
        guard bare.contains(where: { $0.isLetter || $0 == "%" || $0 == "‰" }) else { return nil }
        guard LabReportParser.qualitativePhrase([bare], at: 0) == nil, !LabReportParser.isRangeSeparator(bare) else { return nil }
        // Words beside each other are a remark; a unit's parts hang on "/".
        let joined = bare.replacingOccurrences(of: " /", with: "/").replacingOccurrences(of: "/ ", with: "/")
        return joined.contains(" ") ? nil : litreRepaired(joined)
    }

    /// The recogniser likes to read the small l of litre as a capital I
    /// ("mg/dI", "mU/I"). No unit is counted per I.
    private static func litreRepaired(_ unit: String) -> String {
        for misread in ["/I", "/dI", "/mI"] where unit.hasSuffix(misread) {
            return unit.dropLast() + "l"
        }
        return unit
    }

    /// The reference range a cell holds, also "bis 5,0".
    static func range(from cell: String) -> (low: Double?, high: Double?)? {
        let tokens = cell.split(separator: " ").map(String.init)
        if tokens.count >= 2, ["bis", "tot", "hasta"].contains(tokens[0].lowercased()),
           let high = LabReportParser.number(from: tokens[1])
        {
            return (nil, high)
        }
        return LabReportParser.referenceRange(tokens: tokens, from: 0)
    }

    /// One line, single spaces.
    private static func collapsed(_ cell: String) -> String {
        cell.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
