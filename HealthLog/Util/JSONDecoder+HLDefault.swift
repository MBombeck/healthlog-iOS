import Foundation

public extension JSONDecoder {
    /// Default Decoder fuer alle Repos / Replay-Pfade / Cache-Reads.
    ///
    /// **Date strategy:** akzeptiert
    /// - ISO8601 mit fractional seconds (`2026-05-15T10:30:00.123Z`)
    /// - ISO8601 ohne fractional seconds (`2026-05-15T10:30:00Z`)
    /// - Day-keys im Format `YYYY-MM-DD` (Server-seitig fuer
    ///   `ComplianceDay.date` + andere date-only Felder, parsed als
    ///   Mitternacht UTC) — siehe A4-Audit §3 row 30.
    ///
    /// **Key strategy:** belaesst camelCase (Server schickt camelCase, kein
    /// snake-case-Conversion noetig). Vorher diverged der `OutboxReplayService`
    /// auf `.convertFromSnakeCase` + `.iso8601` ohne fractional — ein Footgun.
    static let hlDefault: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601WithFractionalOrDayKey
        return d
    }()
}

extension JSONDecoder.DateDecodingStrategy {
    /// Tolerantes Date-Decoding: ISO8601 mit/ohne fractional Seconds plus
    /// `YYYY-MM-DD` Day-Key. Day-Keys werden als 00:00 UTC interpretiert,
    /// passend zur Server-Konvention in `medications/intake?scope=compliance`.
    static var iso8601WithFractionalOrDayKey: JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = WireDate.instantOrDayKey(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid date format: \(raw). Expected ISO8601 or YYYY-MM-DD."
            )
        }
    }
}

extension JSONDecoder.DateDecodingStrategy {
    /// ISO8601 with or without fractional seconds — the strict variant without
    /// the `YYYY-MM-DD` day-key fallback above. Moved here verbatim from
    /// `Services/APIClient.swift` so both date strategies live
    /// side by side; no behaviour change.
    static var iso8601WithFractional: JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = WireDate.instant(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(raw)")
        }
    }
}

/// Reads the dates the server and the cache write.
///
/// `ISO8601DateFormatter` costs 57 to 140 µs per value, and a list of 400
/// readings carries 1200 of them (#204). The spellings that actually
/// arrive are read here digit by digit. Anything else goes to the formatters,
/// so what they accept, what they refuse and what they return stays theirs.
enum WireDate {
    /// An instant with its milliseconds, as the server writes it.
    static func exact(_ date: Date) -> String {
        // The formatter cuts off; .123 held as .12299 would lose one.
        ISO8601DateFormatter.fractional.string(from: date.addingTimeInterval(0.0004))
    }

    /// `ISO8601DateFormatter.fractional`, then `.plain`.
    static func instant(_ raw: String) -> Date? {
        fast(raw, dayKey: false) ?? formatterInstant(raw)
    }

    /// ``instant(_:)``, then the UTC day key `YYYY-MM-DD`.
    static func instantOrDayKey(_ raw: String) -> Date? {
        fast(raw, dayKey: true) ?? formatterInstant(raw) ?? DateFormatter.hlDayKey.date(from: raw)
    }

    private static func formatterInstant(_ raw: String) -> Date? {
        ISO8601DateFormatter.fractional.date(from: raw) ?? ISO8601DateFormatter.plain.date(from: raw)
    }

    /// `nil` means "not one of the plain spellings", never "not a date".
    static func fast(_ raw: String, dayKey: Bool) -> Date? {
        var raw = raw
        return raw.withUTF8 { parse($0, dayKey: dayKey) }
    }

    private static func parse(_ bytes: UnsafeBufferPointer<UInt8>, dayKey: Bool) -> Date? {
        guard bytes.count >= 10,
              bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
              let century = pair(bytes, 0), let yearOfCentury = pair(bytes, 2),
              let month = pair(bytes, 5), let day = pair(bytes, 8) else { return nil }
        let year = century * 100 + yearOfCentury
        // The formatters roll 30 February over and switch calendars in 1582;
        // both stay with them.
        guard year >= 1900, (1 ... 12).contains(month), day >= 1, day <= length(ofMonth: month, year: year) else {
            return nil
        }
        let midnight = daysSince1970(year: year, month: month, day: day) * 86400
        if bytes.count == 10 {
            return dayKey ? date(milliseconds: midnight * 1000) : nil
        }

        guard bytes.count >= 20, bytes[10] == UInt8(ascii: "T"),
              bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
              let hour = pair(bytes, 11), let minute = pair(bytes, 14), let second = pair(bytes, 17),
              hour < 24, minute < 60, second < 60 else { return nil }
        var index = 19
        var milliseconds = 0
        if bytes[index] == UInt8(ascii: ".") {
            index += 1
            let start = index
            // The formatter cuts after the third digit and does not round.
            while index < bytes.count, let digit = digit(bytes[index]) {
                switch index - start {
                case 0: milliseconds += digit * 100
                case 1: milliseconds += digit * 10
                case 2: milliseconds += digit
                default: break
                }
                index += 1
            }
            guard (1 ... 9).contains(index - start) else { return nil }
        }
        guard let offset = offset(bytes, at: index) else { return nil }
        let seconds = midnight + hour * 3600 + minute * 60 + second - offset
        return date(milliseconds: seconds * 1000 + milliseconds)
    }

    /// `Z` or `±HH:MM`, up to the last byte, in seconds east of UTC.
    private static func offset(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Int? {
        guard index < bytes.count else { return nil }
        if bytes[index] == UInt8(ascii: "Z") {
            return bytes.count == index + 1 ? 0 : nil
        }
        let sign: Int
        switch bytes[index] {
        case UInt8(ascii: "+"): sign = 1
        case UInt8(ascii: "-"): sign = -1
        default: return nil
        }
        guard bytes.count == index + 6, bytes[index + 3] == UInt8(ascii: ":"),
              let hours = pair(bytes, index + 1), let minutes = pair(bytes, index + 4),
              hours < 24, minutes < 60 else { return nil }
        return sign * (hours * 3600 + minutes * 60)
    }

    private static func digit(_ byte: UInt8) -> Int? {
        let value = Int(byte) - 48
        return (0 ... 9).contains(value) ? value : nil
    }

    private static func pair(_ bytes: UnsafeBufferPointer<UInt8>, _ index: Int) -> Int? {
        guard let tens = digit(bytes[index]), let ones = digit(bytes[index + 1]) else { return nil }
        return tens * 10 + ones
    }

    private static func length(ofMonth month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Days since 1 January 1970 in the Gregorian calendar, counted in years
    /// that start in March, so the leap day is the last day of its year.
    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let shifted = month <= 2 ? year - 1 : year
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        return shifted * 365 + shifted / 4 - shifted / 100 + shifted / 400 + dayOfYear - 719_468
    }

    /// The same arithmetic as the formatters, so the last bit is the same too.
    private static func date(milliseconds: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: Double(milliseconds) / 1000 - Date.timeIntervalBetween1970AndReferenceDate)
    }
}

extension ISO8601DateFormatter {
    /// ISO8601DateFormatter is documented as thread-safe for parsing/formatting once
    /// configured (only `formatOptions` mutation is unsafe — we set it once at init).
    /// Foundation hasn't marked the class Sendable, so we vouch for it under Swift 6
    /// strict concurrency with `nonisolated(unsafe)`.
    nonisolated(unsafe) static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

public extension DateFormatter {
    /// Day-Key Formatter (`YYYY-MM-DD`, UTC). Server emits this format for
    /// `ComplianceDay.date` and similar date-only fields.
    static let hlDayKey: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .iso8601)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
