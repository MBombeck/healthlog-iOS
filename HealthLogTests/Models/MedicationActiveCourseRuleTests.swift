import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Server #1954 — a medication is active while its switch is on and its
/// course has not ended.**
///
/// No new wire field: `active` stays the switch, `courseStatus` is already the
/// resolved value on the read wire, and every reader applies
/// `active && courseStatus != ENDED` (``Medication/countsAsActive``). Before,
/// a course backfilled with an end date in the past sat in the active list,
/// counted as active and kept its local reminders (public HealthLog#1952).
///
/// The rows below leave `intakeActionable` and `remindersActive` out, as a
/// server that resolves the course but folds nothing else in would. That is
/// the case where the switch alone used to decide.
@MainActor
@Suite("Server #1954 — an ended course is not active", .mockURLSession)
struct MedicationActiveCourseRuleTests {
    // MARK: - Fixtures

    /// A daily 08:00 and 20:00 medication, switch on.
    nonisolated static func row(
        id: String = "med-1",
        active: Bool = true,
        courseStatus: String?,
        remindersActive: Bool? = nil
    ) throws -> Medication {
        var fields = [
            "\"id\":\"\(id)\"", "\"name\":\"Amoxicillin\"", "\"dose\":\"500 mg\"", "\"active\":\(active)",
            "\"notificationsEnabled\":true", "\"liveActivityEnabled\":true",
            "\"schedules\":[{\"windowStart\":\"08:00\",\"timesOfDay\":[\"08:00\",\"20:00\"],\"scheduleType\":\"SCHEDULED\"}]"
        ]
        if let courseStatus { fields.append("\"courseStatus\":\"\(courseStatus)\"") }
        if let remindersActive { fields.append("\"remindersActive\":\(remindersActive)") }
        let json = "{" + fields.joined(separator: ",") + "}"
        return try JSONDecoder.hlDefault.decode(MedicationWireDTO.self, from: Data(json.utf8)).toDomain()
    }

    private func makeStore() throws -> MedicationsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            cfAccessClientID: nil,
            cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let client = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let repo = try MedicationsRepository(api: client, outbox: OutboxQueue(inMemory: true))
        return MedicationsStore(repo: repo)
    }

    // MARK: - The rule

    @Test("switch on and course not ended: active; an ended course or the switch off: not")
    func rule() throws {
        #expect(try Self.row(courseStatus: "CURRENT").countsAsActive)
        #expect(try Self.row(courseStatus: "UPCOMING").countsAsActive, "an upcoming course stays active")
        #expect(try Self.row(courseStatus: nil).countsAsActive, "a server without courseStatus keeps the switch")
        #expect(try Self.row(courseStatus: "SOMETHING_NEW").countsAsActive, "an unknown word changes nothing")
        #expect(try !Self.row(courseStatus: "ENDED").countsAsActive)
        #expect(try !Self.row(active: false, courseStatus: "CURRENT").countsAsActive)
        // The switch itself is untouched: pausing and the edit sheet still read it.
        #expect(try Self.row(courseStatus: "ENDED").active)
    }

    // MARK: - List and counts

    @Test("an ended course leaves the active list and moves under the inactive rows")
    func activeListSplit() throws {
        let store = try makeStore()
        try store._testForceSet(medications: [
            Self.row(id: "running", courseStatus: "CURRENT"),
            Self.row(id: "ended", courseStatus: "ENDED"),
            Self.row(id: "paused", active: false, courseStatus: "CURRENT")
        ])
        #expect(store.activeMedications.map(\.id) == ["running"])
        #expect(Set(store.archivedMedications.map(\.id)) == ["ended", "paused"])
    }

    @Test("the archived section opens an ended course instead of offering a restore that changes nothing")
    func archivedRowOpensEndedCourse() throws {
        #expect(try ArchivedMedicationsSection.endedCourseOnly(Self.row(courseStatus: "ENDED")))
        // #230: ended reads ended whatever the switch says.
        #expect(try ArchivedMedicationsSection.endedCourseOnly(Self.row(active: false, courseStatus: "ENDED")))
        #expect(try !ArchivedMedicationsSection.endedCourseOnly(Self.row(active: false, courseStatus: "CURRENT")))
    }

    @Test("the row reads Ended and the window status says nothing for an ended course")
    func rowAndWindow() throws {
        let ended = try Self.row(courseStatus: "ENDED")
        #expect(ActiveMedicationDisplayState.from(medication: ended) == .beendet)
        #expect(MedicationWindowStatus.reduce(medication: ended) == nil)
        let running = try Self.row(courseStatus: "CURRENT")
        #expect(ActiveMedicationDisplayState.from(medication: running) == .aktiv)
    }

    // MARK: - Ended reads ended, whatever the switch says (#230)

    /// A course entered with both dates in the past: as a single dose the
    /// server turned its switch off, as a daily course the switch is on.
    nonisolated static func pastCourse(singleDose: Bool) throws -> Medication {
        let json = """
        {"id":"\(singleDose ? "once" : "daily")","name":"Amoxicillin","dose":"500 mg","active":\(!singleDose),\
        "oneShot":\(singleDose),"startsOn":"2026-11-02","endsOn":"2026-11-02","courseStatus":"ENDED",\
        "pausedAt":\(singleDose ? "\"2026-11-03T08:00:00.000Z\"" : "null"),\
        "schedules":[{"windowStart":"08:00","timesOfDay":["08:00"],"scheduleType":"SCHEDULED"}]}
        """
        return try JSONDecoder.hlDefault.decode(MedicationWireDTO.self, from: Data(json.utf8)).toDomain()
    }

    @Test("a single dose and a daily course with the same past dates read the same: Ended, nothing to pause or resume")
    func endedReadsEndedWhateverTheSwitch() throws {
        let once = try Self.pastCourse(singleDose: true)
        let daily = try Self.pastCourse(singleDose: false)
        #expect(!once.active && daily.active, "the fixture keeps the two switches apart")
        for medication in [once, daily] {
            #expect(ActiveMedicationDisplayState.from(medication: medication) == .beendet, "\(medication.id)")
            #expect(ArchivedMedicationsSection.endedCourseOnly(medication), "\(medication.id)")
            let offered = MedicationLifecycleAction.offered(for: medication)
            #expect(!offered.contains(.pause) && !offered.contains(.reactivate), "\(medication.id): \(offered)")
        }
        #expect(
            ActiveMedicationDisplayState.from(medication: once) == ActiveMedicationDisplayState.from(medication: daily)
        )
    }

    @Test("only a course that has not ended reads Paused with the switch off and offers resume")
    func pausedOnlyWhileNotEnded() throws {
        let paused = try Self.row(active: false, courseStatus: "CURRENT")
        #expect(ActiveMedicationDisplayState.from(medication: paused) == .pausiert)
        #expect(MedicationLifecycleAction.offered(for: paused) == [.reactivate])
        let running = try Self.row(courseStatus: "CURRENT")
        #expect(MedicationLifecycleAction.offered(for: running).contains(.pause))
        let upcomingPaused = try Self.row(active: false, courseStatus: "UPCOMING")
        #expect(ActiveMedicationDisplayState.from(medication: upcomingPaused) == .pausiert)
    }

    // MARK: - Reminders, widget, Live Activity

    @Test("an ended course arms no local reminder, even with a stale remindersActive")
    func noReminder() throws {
        #expect(try MedicationReminderDeliveryPolicy.plansLocalReminder(for: Self.row(courseStatus: "CURRENT")))
        #expect(try !MedicationReminderDeliveryPolicy.plansLocalReminder(for: Self.row(courseStatus: "ENDED")))
        #expect(try !MedicationReminderDeliveryPolicy.plansLocalReminder(
            for: Self.row(courseStatus: "ENDED", remindersActive: true)
        ))
        #expect(try !MedicationReminderDeliveryPolicy.deliversLocally(
            notificationsAuthorized: true,
            medications: [Self.row(courseStatus: "ENDED")]
        ), "the clientManaged claim never rests on an ended course")
    }

    @Test("the widget lists no upcoming dose and the Live Activity picks none for an ended course")
    func widgetAndLiveActivity() throws {
        let now = Date()
        let calendar = Calendar.current
        let ended = try Self.row(courseStatus: "ENDED")
        let running = try Self.row(courseStatus: "CURRENT")
        #expect(WidgetSnapshot.upcomingOpenDoses(
            medications: [ended], intakes: [], excluding: nil, now: now, calendar: calendar
        ).isEmpty)
        #expect(!WidgetSnapshot.upcomingOpenDoses(
            medications: [running], intakes: [], excluding: nil, now: now, calendar: calendar
        ).isEmpty)
        #expect(MedicationLiveActivityPlan.doseToSurface(
            medications: [ended], intakes: [], now: now, calendar: calendar, serverDoseState: false
        ) == nil)
    }
}

#if canImport(SpeziScheduler) && canImport(UserNotifications)
    /// **The update path.** A build before #1954 armed local reminders for a
    /// medication whose course had ended while its switch stayed on: it read
    /// the switch alone, so it planned exactly what it plans for the same row
    /// without a course status. After the update the first reconcile, on the
    /// cached list or the fresh one, leaves that medication out of the planned
    /// set, and `purgeOrphanedTasks` withdraws what was armed.
    @MainActor
    @Suite("Server #1954 — reminders armed for an ended course are withdrawn after the update")
    struct MedicationActiveCourseUpdatePathTests {
        @Test("tasks the previous build armed for the ended course are purged; others stay")
        func armedRemindersArePurged() throws {
            let now = Date()
            // What the previous build armed: it did not read courseStatus.
            let armedBefore = try MedicationsSchedulerModule.desiredTaskIDs(
                for: [MedicationActiveCourseRuleTests.row(courseStatus: nil)], now: now
            )
            #expect(!armedBefore.isEmpty, "the fixture must arm something, or the test proves nothing")

            // The list the updated build reads: from the cache, which kept the
            // status (a domain round trip), and from the server.
            let fresh = try MedicationActiveCourseRuleTests.row(courseStatus: "ENDED")
            let cached = try JSONDecoder().decode(Medication.self, from: JSONEncoder().encode(fresh))
            #expect(cached.courseStatus == .ended)

            for medications in [[cached], [fresh]] {
                let desired = MedicationsSchedulerModule.desiredTaskIDs(for: medications, now: now)
                #expect(desired.isEmpty)
                let purged = MedicationsSchedulerModule.orphanTaskIDs(
                    existing: armedBefore.union(["questionnaire-daily"]), desired: desired
                )
                #expect(purged == armedBefore)
            }
        }

        @Test("a running course next to the ended one keeps its reminders")
        func runningCourseKeepsReminders() throws {
            let now = Date()
            let running = try MedicationActiveCourseRuleTests.row(id: "med-running", courseStatus: "CURRENT")
            let ended = try MedicationActiveCourseRuleTests.row(id: "med-ended", courseStatus: "ENDED")
            let desired = MedicationsSchedulerModule.desiredTaskIDs(for: [running, ended], now: now)
            #expect(desired == MedicationsSchedulerModule.desiredTaskIDs(for: [running], now: now))
            #expect(!desired.isEmpty)
        }
    }
#endif
