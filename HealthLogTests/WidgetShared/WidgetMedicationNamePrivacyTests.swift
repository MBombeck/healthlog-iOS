#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// "Hide medication name" reached the reminder, the Live Activity and the
    /// alarm. The dose widget on the same Lock Screen went on naming the
    /// medication, and so did "My overview".
    @Suite("Widgets follow the medication name switches")
    struct WidgetMedicationNamePrivacyTests {
        private static let due = Date(timeIntervalSince1970: 1_790_000_000)

        private func dose(_ id: String, _ name: String, _ minutes: Double) -> WidgetSnapshot.NextDose {
            .init(medicationId: id, medicationName: name, doseText: "50 mg", scheduledAt: Self.due.addingTimeInterval(minutes * 60))
        }

        private func store() throws -> WidgetSnapshotStore {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-names-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let store = WidgetSnapshotStore(url: folder.appendingPathComponent("snapshot.json"))
            // Written with the names, as an app before this change wrote it.
            try store.write(WidgetSnapshot(
                nextDose: dose("m1", "Sertralin", 0),
                compliance: .init(scheduled: 2, taken: 0),
                upcomingDoses: [dose("m2", "Descovy", 60)],
                generatedAt: Self.due
            ))
            return store
        }

        @Test("With a switch on no dose names its medication, and Taken still finds it")
        func hidden() throws {
            let shown = try #require(try store().readForDisplay(hidesMedicationNames: true))
            let doses = try [#require(shown.nextDose)] + shown.upcomingDoses
            #expect(doses.map(\.medicationId) == ["m1", "m2"])
            #expect(doses.map(\.scheduledAt) == [Self.due, Self.due.addingTimeInterval(3600)])
            for dose in doses {
                #expect(dose.medicationName == String(localized: "Medication reminder"))
                #expect(dose.doseText.isEmpty)
            }
            #expect(shown.compliance.scheduled == 2)
        }

        @Test("With both switches off the widget and the app read the same")
        func plain() throws {
            let store = try store()
            let shown = try #require(store.readForDisplay(hidesMedicationNames: false))
            #expect(shown == store.read())
            #expect(shown.nextDose?.medicationName == "Sertralin")
            #expect(shown.nextDose?.doseText == "50 mg")
        }

        @Test("Either switch hides the name")
        func switches() throws {
            for key in [LockScreenPrivacy.hideMedicationNameKey, LockScreenPrivacy.hideNotificationContentKey] {
                let name = "hl.tests.widgetNames.\(UUID().uuidString)"
                let defaults = try #require(UserDefaults(suiteName: name))
                defer { defaults.removePersistentDomain(forName: name) }
                #expect(!LockScreenPrivacy.hideMedicationName(defaults: defaults))
                defaults.set(true, forKey: key)
                #expect(LockScreenPrivacy.hideMedicationName(defaults: defaults))
            }
        }
    }
#endif
