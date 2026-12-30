import Foundation
@testable import HealthLog
import Testing

/// The report's language is chosen for the reader, not taken from the app. The
/// dose was printed in the app's language: a Russian app gave a German doctor
/// "таб." where the page said "Medikation" above it.
@MainActor
@Suite("Doctor report: units that are words")
struct DoctorReportWordedUnitsTests {
    /// One tablet, as every language's table has it.
    private static let halfATablet: [ReportLocale: String] = [
        .de: "0,5 Tablette",
        .en: "0.5 tablet",
        .nl: "0,5 tablet",
        .ko: "0.5 정",
        .es: "0,5 comprimido",
        .ru: "0,5 таб.",
        .zhHans: "0.5 片"
    ]

    @Test("a dose takes its unit and its separator from the report", arguments: ReportLocale.allCases)
    func dose(locale: ReportLocale) throws {
        let expected = try #require(Self.halfATablet[locale])
        #expect(Self.plain(DoctorReportStrings.dose("0.5 tablets", locale)) == expected)
        #expect(DoctorReportStrings.dose("500 mg", locale) == "500 mg")
        #expect(DoctorReportStrings.dose("2 in the evening", locale) == "2 in the evening")
    }

    /// Two languages with different words: the app has only one, so one of the
    /// two pages differs from it on every device the suite runs on.
    @Test("active and ended medications print the dose in the report's language", arguments: [ReportLocale.de, .en])
    func page(locale: ReportLocale) async throws {
        let expected = try #require(Self.halfATablet[locale])
        let text = try await Self.plain(DoctorReportLanguageTableTests.renderedText(locale, of: Self.snapshot))
        let lines = text.split(separator: "\n")
        #expect(lines.contains { $0.contains(expected) && $0.contains("08:00") }, "active medication: \(text)")
        #expect(lines.contains { $0.contains(expected) && $0.contains("Ended") }, "ended medication: \(text)")
    }

    @Test("the units of a measurement that are words follow the report too")
    func measurementUnits() {
        #expect(DoctorReportStrings.unit(.insulinDelivery, .de) == "IE")
        #expect(DoctorReportStrings.unit(.insulinDelivery, .en) == "IU")
        #expect(DoctorReportStrings.unit(.inhalerUsage, .de) == "Hübe")
        #expect(DoctorReportStrings.unit(.inhalerUsage, .en) == "puffs")
        #expect(DoctorReportStrings.unit(.weight, .ru) == "kg")
        #expect(ValueFormatter.format(4.5, kind: .insulinDelivery, units: .standard, locale: .de) == "4,5 IE")
        #expect(ValueFormatter.format(4.5, kind: .insulinDelivery, units: .standard, locale: .en) == "4.5 IU")
        #expect(MetricKind.inhalerUsage.unit == String(localized: "measurements.unit.puffs"))
        #expect(MetricKind.insulinDelivery.unit == String(localized: "measurements.unit.insulinUnits"))
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private static let snapshot = DoctorReportSpecBuilder.Snapshot(
        patientName: "Anna Fischer",
        appVersion: "1.8.0 (361)",
        measurements: [],
        medications: [medication("a", "Current"), medication("b", "Ended", archivedAt: Date(timeIntervalSince1970: 1_770_000_000))],
        moodEntries: []
    )

    private static func medication(_ id: String, _ name: String, archivedAt: Date? = nil) -> Medication {
        Medication(
            id: id,
            name: name,
            dose: "0.5 tablets",
            schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)]),
            // Archiving switches a medication off; the stamp alone does not end it.
            active: archivedAt == nil,
            archivedAt: archivedAt
        )
    }
}
