import Foundation
import Testing

/// **No surface works out the next dose itself.** The rule is
/// ``MedicationNextDose``; a screen that asked the plan alone named a dose
/// that had been taken forty minutes before.
@Suite("Next dose: one rule, no copies")
struct NextDoseGuardTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The rule, the engine, and the lists of doses that leave out every
    /// settled one (`isResolved`, `occurrenceIsResolved`).
    private static let mayAskThePlan: Set = [
        "MedicationNextDose.swift", "MedicationRecurrenceEngine.swift", "MedicationReminderClock+Plan.swift",
        "MedicationLiveActivityPlan.swift", "WidgetSnapshotMapping.swift", "WatchSnapshotBuilder.swift"
    ]

    /// Where the server's own date is read: the rule and what grades by it.
    /// Everyone here gets the medication after ``MedicationNextDose/settling(_:doses:openSlots:timeZone:now:)``.
    private static let mayReadTheDate: Set = [
        "MedicationNextDose.swift", "MedicationRecurrenceEngine.swift", "MedicationWindowStatus.swift", "Medication.swift",
        "MedicationLiveActivityAhead.swift", "WidgetSnapshotMapping.swift", "MedicationHeroNextDose.swift", "TodayMedicationLine.swift",
        "MedicationsStore+NextDose.swift"
    ]

    private static func sources() throws -> [(name: String, code: String)] {
        try ["HealthLog", "HealthLogWidgets", "HealthLogWatch", "HealthLogWatchWidgets", "NotificationServiceExtension"].flatMap { folder in
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            return try (files?.allObjects ?? []).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { file in
                let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.drop { $0 == " " }.hasPrefix("//") }.joined(separator: "\n")
                return (file.lastPathComponent, code)
            }
        }
    }

    private static func offenders(_ pattern: String, allowed: Set<String> = []) throws -> [String] {
        let regex = try Regex(pattern)
        let all = try sources()
        #expect(all.count > 500, "the scan reads the sources")
        return all.filter { !allowed.contains($0.name) && $0.code.contains(regex) }.map(\.name).sorted()
    }

    /// No word boundaries in these patterns: Swift sees none at the dot of `a.b`.
    @Test("only the rule and the filtered dose lists ask the plan for an occurrence")
    func planAskedOnce() throws {
        #expect(try Self.offenders(#"MedicationRecurrenceEngine\s*\.nextOccurrence\("#, allowed: Self.mayAskThePlan) == [])
        for name in Self.mayAskThePlan {
            #expect(try Self.sources().contains { $0.name == name }, "\(name) is gone: take it off the list")
        }
    }

    @Test("a medication's nextDueAt is read by the rule and by what gets the settled medication")
    func dateReadOnce() throws {
        #expect(try Self.offenders(#"(medication|med|\$0)\.nextDueAt"#, allowed: Self.mayReadTheDate)
            .filter { !$0.contains("Vorsorge") } == [])
    }

    @Test("a button without a time asks the one rule which dose it means")
    func tapDoseOnce() throws {
        #expect(try Self.offenders(#"openDose\(\s*medicationId"#, allowed: ["MedicationDetailDoseActions.swift"]) == [])
        #expect(try Self.offenders("resolveDispatchDose") == [])
    }

    @Test("widgets, watch, Live Activity, reminders and alarms get the settled list")
    func surfacesGetSettledList() throws {
        let surfaces: Set = [
            "AppContainer+LiveActivity.swift", "AppContainer+Watch.swift", "AppContainer+Widgets.swift",
            "AppContainer+DeviceRegistration.swift", "MedicationsStore+LocalPlanning.swift",
            "AnstehendeEinnahmenSheet.swift", "ComplianceRingCard.swift"
        ]
        let found = try Self.sources().filter { surfaces.contains($0.name) }
        #expect(found.count == surfaces.count)
        let raw = try Regex(#"medications: (medicationsStore|store)\.medications,\s|\?\? true \? medications\b"#)
        #expect(found.filter { $0.code.contains(raw) }.map(\.name) == [])
        let settled = try Regex("dueMedications|settlingNextDose")
        #expect(found.filter { !$0.code.contains(settled) }.map(\.name) == [])
    }
}
