// App-target symbols (the Home views) aren't in the SPM library; skip under
// the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **"To do today": every row with real logic** (Alex, 28 Nov 2026). A
    /// tap opens the row's page as before, pulled to the right it is put off
    /// ("Später": a dose for an hour, the rest until tomorrow, on the device,
    /// held over a restart), pulled to the left it runs its main action
    /// ("Genommen" for the next dose, the check-up's page, putting a hint
    /// away). VoiceOver has the same actions by name.
    @MainActor
    @Suite("To do today: tap, later and the main action", .serialized, .mockURLSession)
    struct TodayToDoActionTests {
        private static func digest(_ json: String) throws -> DailyDigest {
            try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(json.utf8))
        }

        private static var entries: [TodayMorningPresentation.ToDoEntry] {
            get throws {
                try TodayMorningPresentation.toDoEntries(digest(MorningBlockLayoutTests.fullDigestJSON))
            }
        }

        private static func hint(_ kind: String) throws -> TodayMorningPresentation.ToDoEntry {
            try #require(entries.first { entry in
                if case let .hint(item) = entry { return item.kind == kind }
                return false
            })
        }

        private static var medications: TodayMorningPresentation.ToDoEntry {
            get throws {
                try #require(entries.first { entry in
                    if case let .fact(row) = entry { return row.isMedications }
                    return false
                })
            }
        }

        // MARK: - Main action and tap

        @Test("the medications row takes the next dose and opens the intake sheet on a tap")
        func medicationsRow() throws {
            let row = try Self.medications
            #expect(TodayMorningPresentation.main(for: row, canTakeDose: true) == .takeNextDose)
            #expect(TodayMorningPresentation.main(for: row, canTakeDose: false) == nil)
            #expect(TodayMorningPresentation.tap(for: row) == .showIntakes)
            #expect(TodayToDoMain.takeNextDose.title == String(localized: "Taken"))
            // A taken dose changes the row, it does not take it away.
            #expect(TodayToDoMain.takeNextDose.keepsRow)
        }

        @Test("a due dose's hint takes the dose too; its tap keeps the intake sheet")
        func doseHint() throws {
            let row = try Self.hint("dose_window")
            #expect(TodayMorningPresentation.main(for: row, canTakeDose: true) == .takeNextDose)
            guard case let .perform(action) = TodayMorningPresentation.tap(for: row) else {
                Issue.record("the dose hint keeps its tap")
                return
            }
            #expect(TodayHeroActionRoute.resolve(intent: action.intent, href: action.href) == .intakes)
        }

        @Test("a check-up opens the care page, on a tap and pulled to the left (there is no done for it)")
        func checkUp() throws {
            let row = try #require(try TodayMorningPresentation.toDoEntries(
                Self.digest(MorningBlockLayoutTests.shortDigestJSON.replacingOccurrences(
                    of: #""status": "info", "actions": []"#,
                    with: #""status": "info", "actions": [{ "labelKey": "daily.action.viewCheckups", "intent": "checkup.view", "href": "/checkups" }]"#
                ))
            ).first { $0.baseID.hasPrefix("hint:preventive_care") })
            guard case let .perform(action) = TodayMorningPresentation.main(for: row, canTakeDose: true) else {
                Issue.record("the check-up's main action is its page")
                return
            }
            #expect(action.intent == "checkup.view")
            #expect(TodayMorningPresentation.tap(for: row) == .perform(action))
            #expect(TodayToDoSnooze.span(for: row) == .untilTomorrow)
        }

        @Test("a hint with nothing to do is put away on the server; the check-in keeps its answers and has no swipe action")
        func hideAndAnswers() throws {
            let milestone = try Self.hint("milestone")
            #expect(TodayMorningPresentation.main(for: milestone, canTakeDose: true) == .hide(itemKey: "milestone:30d"))
            #expect(TodayMorningPresentation.tap(for: milestone) == nil)
            let checkin = try Self.hint("coach_checkin")
            #expect(TodayMorningPresentation.main(for: checkin, canTakeDose: true) == nil)
            #expect(TodayMorningPresentation.answers(for: checkin).count == 2)
            #expect(TodayMorningPresentation.answers(for: milestone).isEmpty)
        }

        @Test("every row reads title over meta line")
        func titleAndMeta() throws {
            let row = try Self.medications
            #expect(TodayMorningPresentation.title(for: row) == "Medications")
            #expect(TodayMorningPresentation.meta(for: row) == "3 of 5 taken")
            let hint = try Self.hint("dose_window")
            #expect(TodayMorningPresentation.title(for: hint) == "Medication due")
            #expect(TodayMorningPresentation.meta(for: hint) == "Lisinopril is due today.")
            #expect(HLHomeRowLabels.titleRole == .rowTitle)
            #expect(HLHomeRowLabels.metaRole == .note)
        }

        // MARK: - Later

        @Test("later: a dose comes back after an hour, everything else at the start of the next day")
        func laterSpans() throws {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
            let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 16, minute: 35)))
            #expect(try TodayToDoSnooze.span(for: Self.medications) == .hour)
            #expect(try TodayToDoSnooze.span(for: Self.hint("dose_window")) == .hour)
            #expect(try TodayToDoSnooze.span(for: Self.hint("milestone")) == .untilTomorrow)
            #expect(TodayToDoSnooze.until(.hour, now: now, calendar: calendar) == now.addingTimeInterval(3600))
            let tomorrow = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29)))
            #expect(TodayToDoSnooze.until(.untilTomorrow, now: now, calendar: calendar) == tomorrow)
        }

        @Test("a held row leaves the card and comes back once its hold has run out")
        func holdsFilterRows() throws {
            let entries = try Self.entries
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let key = try Self.medications.baseID
            let held = TodayToDoSnooze.visible(entries, holds: [key: now.addingTimeInterval(60)], now: now)
            #expect(held.count == entries.count - 1)
            #expect(try !held.contains(Self.medications))
            let back = TodayToDoSnooze.visible(entries, holds: [key: now.addingTimeInterval(-1)], now: now)
            #expect(back == entries)
        }

        private static func store(_ defaults: UserDefaults, now: Date) -> DailyDigestStore {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local"),
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DailyDigestStore(repo: DailyDigestRepository(api: api), defaults: defaults)
            store.now = { now }
            return store
        }

        @Test("a hold survives a restart (a new store on the same defaults) and is gone after sign-out")
        func holdsPersistAndClear() throws {
            let suite = "TodayToDoActionTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let now = Date(timeIntervalSince1970: 1_800_000_000)

            let first = Self.store(defaults, now: now)
            first.snoozeToDo(key: "fact:Medications", until: now.addingTimeInterval(3600))
            #expect(first.activeToDoHolds().keys.contains("fact:Medications"))

            // A new process reads the same defaults.
            let second = Self.store(defaults, now: now)
            #expect(second.activeToDoHolds()["fact:Medications"] == now.addingTimeInterval(3600))
            // An hour later the hold has run out.
            let later = Self.store(defaults, now: now.addingTimeInterval(3601))
            #expect(later.activeToDoHolds().isEmpty)

            second.clearOnLogout()
            #expect(second.toDoHolds.isEmpty)
            #expect(defaults.object(forKey: DailyDigestStore.toDoHoldsKey) == nil)
            #expect(Self.store(defaults, now: now).toDoHolds.isEmpty)
        }
    }

#endif
