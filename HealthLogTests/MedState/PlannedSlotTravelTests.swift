import Foundation
@testable import HealthLog
import Testing
#if canImport(UserNotifications)
    import UserNotifications
#endif

// swiftlint:disable force_unwrapping

/// **A reminder books the dose it was planned for, wherever the phone is.**
///
/// The account is in Berlin. Whatever the plan arms, an alarm, its snooze or a
/// banner, must on the tap name a slot the account's plan has, ring at that
/// slot's wall-clock time where the phone is, and ring once per slot. Before,
/// single alarms and reminders rang on the account's clock (02:00 in New York)
/// and booked as if they had rung on the phone's: the server knew no such slot
/// and refused the take.
@Suite("A planned reminder books its own slot, at home and away")
struct PlannedSlotTravelTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let cadence: Cadence
        var endsOn: Date?
        var oneShot = false
        /// The server's next due date, as it stands on Monday 2026-11-23.
        var nextDueAt: Date?
        var testDescription: String {
            name
        }
    }

    static let berlin = TimeZone(identifier: "Europe/Berlin")!
    static let zones = ["Europe/Berlin", "America/New_York", "Atlantic/Canary", "Asia/Bangkok", "Pacific/Auckland", "Pacific/Honolulu"]
    static let monday = at(23, 8)

    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 11, zone: TimeZone = berlin) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func day(_ ymd: String) -> Date {
        ISO8601DateFormatter().date(from: "\(ymd)T00:00:00Z")!
    }

    static let cases: [Case] = [
        Case(name: "daily, ends soon", cadence: .daily, endsOn: day("2026-12-05")),
        Case(name: "daily, open", cadence: .daily),
        Case(name: "weekdays", cadence: .weekdays([.mon, .thu])),
        Case(name: "every two weeks, server date", cadence: .everyNWeeks(interval: 2, days: [.mon]), nextDueAt: monday),
        Case(name: "every two weeks, own rule", cadence: .everyNWeeks(interval: 2, days: [.mon])),
        Case(name: "monthly on the 31st", cadence: .monthly(day: 31)),
        Case(name: "monthly on the 23rd, server date", cadence: .monthly(day: 23), nextDueAt: monday),
        Case(name: "rolling, server date", cadence: .rolling(intervalDays: 10), nextDueAt: monday),
        Case(name: "once", cadence: .oneShot, oneShot: true),
        Case(name: "three weeks on, one off", cadence: .cyclic(weeksOn: 3, weeksOff: 1), nextDueAt: monday)
    ]

    private static func medication(_ test: Case) -> Medication {
        let time = TimeOfDay(hour: 8, minute: 0)
        let lastTaken: Date? = if case .rolling = test.cadence { at(13, 8) } else { nil }
        return Medication(
            id: "m1",
            name: "Med",
            dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(cadence: test.cadence, timesOfDay: [time], windowStart: time)]),
            lastTakenAt: lastTaken,
            notificationsEnabled: true,
            active: true,
            startsOn: test.oneShot ? day("2026-11-23") : day("2026-11-09"),
            endsOn: test.endsOn,
            oneShot: test.oneShot,
            createdAt: day("2026-11-01"),
            nextDueAt: test.nextDueAt
        )
    }

    /// Every slot the account's plan has around the test's days.
    private static func slots(of medication: Medication, now: Date) -> [Date] {
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: berlin, now: now)
        return medication.schedule.entries.flatMap {
            MedicationRecurrenceEngine.occurrences(
                in: at(1, 0) ... at(31, 0, month: 1, zone: .gmt).addingTimeInterval(400 * 86400),
                entry: $0,
                context: context
            )
        }.map(\.at)
    }

    /// The moments of the week the app plans at, on the phone's clock: the
    /// evening before the dose, and an hour before it rings.
    private static func plannings(_ device: TimeZone) -> [Date] {
        [at(22, 21, zone: device), at(23, 7, zone: device)]
    }

    private static func clock(_ instant: Date, _ zone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
    }

    // MARK: - Alarm and snooze

    @Test("the critical alarm and its snooze", arguments: cases, zones)
    func alarm(_ test: Case, zone: String) throws {
        let device = try #require(TimeZone(identifier: zone))
        let medication = Self.medication(test)
        var deviceCalendar = Calendar(identifier: .gregorian)
        deviceCalendar.timeZone = device
        for now in Self.plannings(device) {
            let slots = Self.slots(of: medication, now: now)
            let planned = CriticalMedAlarmRouting.plannedAlarms(
                for: medication, now: now, timeZone: Self.berlin, deviceTimeZone: device
            )
            #expect(!planned.isEmpty)
            for plan in planned {
                let ring: Date
                let plannedSlot: Date?
                switch plan {
                case let .weekly(slot):
                    ring = CriticalMedAlarmService.nextFireInstant(
                        hour: slot.hour, minute: slot.minute, weekdays: slot.weekdays, now: now, calendar: deviceCalendar
                    )
                    plannedSlot = nil
                case let .fixed(at, slot):
                    ring = at
                    plannedSlot = slot
                }
                #expect(ring > now)
                // The tap at the ring, and the tap on the snooze half an hour later.
                for tap in [ring.addingTimeInterval(20), ring.addingTimeInterval(1800)] {
                    let occurrence = CriticalMedAlarmRouting.occurrence(of: ring, now: tap, deviceTimeZone: device)
                    let booking = MedicationReminderSlot.booking(
                        deliveredAt: occurrence, plannedSlot: plannedSlot, deviceTimeZone: device, accountTimeZone: Self.berlin
                    )
                    let named = booking.pin ?? booking.scheduledFor
                    #expect(slots.contains { abs($0.timeIntervalSince(named)) <= 60 }, "\(named) is no slot of the plan")
                    #expect(Self.clock(ring, device) == Self.clock(named, Self.berlin), "rings at the dose's time on the phone's clock")
                    if device == Self.berlin { #expect(booking.pin == nil) }
                }
            }
        }
    }

    // MARK: - Banner

    @Test("the armed single reminders, through userInfo to the booking", arguments: cases, zones)
    @MainActor
    func banner(_ test: Case, zone: String) throws {
        let device = try #require(TimeZone(identifier: zone))
        let medication = Self.medication(test)
        for now in Self.plannings(device) {
            let slots = Self.slots(of: medication, now: now)
            let single = MedicationsSchedulerModule.projections(
                for: medication, now: now, clock: .init(account: Self.berlin, device: device)
            ).filter { $0.schedule.recurrence == nil }
            var named: [Date] = []
            for projection in single {
                let slot = try #require(projection.accountSlot)
                let content = UNMutableNotificationContent()
                HealthLogStandard.rewriteMedicationNotificationContent(
                    taskID: MedicationsSchedulerModule.taskID(medicationID: "m1", slotKey: projection.slotKey),
                    content: content,
                    plannedSlot: MedicationsSchedulerModule.accountSlot(fromTags: [
                        "medication", MedicationsSchedulerModule.accountSlotTag(slot)
                    ])
                )
                let ring = projection.schedule.start
                let action = NotificationService.doseAction(
                    userInfo: content.userInfo, deliveredAt: ring, deviceTimeZone: device, accountTimeZone: Self.berlin
                )
                let booked = try #require(action.payload?.scheduledFor)
                #expect(ring > now)
                #expect(slots.contains { abs($0.timeIntervalSince(booked)) <= 60 }, "\(booked) is no slot of the plan")
                #expect(Self.clock(ring, device) == Self.clock(booked, Self.berlin))
                #expect(action.slotPin == (device == Self.berlin ? nil : booked))
                named.append(booked)
            }
            #expect(Set(named).count == named.count, "one reminder per dose")
        }
    }

    // MARK: - Edges

    @Test("planned at home, rung after a flight: the slot stays the planned one")
    func plannedBeforeTheFlight() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let booking = MedicationReminderSlot.booking(
            deliveredAt: Self.monday, plannedSlot: Self.monday, deviceTimeZone: newYork, accountTimeZone: Self.berlin
        )
        #expect(booking.pin == Self.monday)
        #expect(booking.scheduledFor == Self.monday)
    }

    @Test("west of home a slot past on the account's clock still rings, once it is not taken")
    func passedOnTheAccountClock() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        // 03:00 in New York, 09:00 in Berlin: the server already names the dose after this one.
        let now = Self.at(23, 9)
        let medication = Self.medication(Case(
            name: "", cadence: .everyNWeeks(interval: 2, days: [.mon]), nextDueAt: Self.at(7, 8, month: 12)
        ))
        let open = CriticalMedAlarmRouting.plannedAlarms(for: medication, now: now, timeZone: Self.berlin, deviceTimeZone: newYork)
        #expect(open == [.fixed(at: Self.at(23, 8, zone: newYork), slot: Self.monday)])
        let taken = CriticalMedAlarmRouting.plannedAlarms(
            for: medication, now: now, timeZone: Self.berlin,
            resolvedSlots: [.init(medicationId: "m1", scheduledAt: Self.monday)], deviceTimeZone: newYork
        )
        #expect(taken == [.fixed(at: Self.at(7, 8, month: 12, zone: newYork), slot: Self.at(7, 8, month: 12))])
    }

    @Test("away, the 08:00 slot does not silence the 14:00 reminder that rings at its instant")
    func instantIsNoMatchAway() throws {
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        // Bangkok is six hours ahead: 14:00 there is 08:00 in Berlin.
        let afternoon = MedicationReminderCompletion.ReminderEvent(index: 1, medicationId: "m1", start: Self.at(23, 14, zone: bangkok))
        #expect(afternoon.start == Self.monday)
        let picks = MedicationReminderCompletion.eventsToComplete(
            events: [afternoon], slots: [.init(medicationId: "m1", scheduledAt: Self.monday)],
            deviceTimeZone: bangkok, accountTimeZone: Self.berlin
        )
        #expect(picks.isEmpty)

        let info: [AnyHashable: Any] = [
            "medicationId": "m1", "speziScheduled": true, ResolvedReminderPlan.accountTimeZoneKey: "Europe/Berlin"
        ]
        let reminder = ResolvedReminderPlan.reminder(
            identifier: "r", userInfo: info, firesAt: afternoon.start, repeats: true, deviceTimeZone: bangkok
        )
        #expect(!ResolvedReminderPlan.isResolved(reminder, by: [ResolvedDose(medicationId: "m1", slotAt: Self.monday)]))
        #expect(ResolvedReminderPlan.isResolved(reminder, by: [ResolvedDose(medicationId: "m1", slotAt: Self.at(23, 14))]))
    }

    @Test("update path: an alarm or banner of an older build names no slot and is read by its wall clock")
    func olderBuild() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let ring = Self.at(23, 8, zone: newYork)
        #expect(MedTakenAlarmIntent().accountSlot == nil)
        let action = NotificationService.doseAction(
            userInfo: ["medicationId": "m1", "eventType": "MEDICATION_REMINDER", "speziScheduled": true],
            deliveredAt: ring, deviceTimeZone: newYork, accountTimeZone: Self.berlin
        )
        #expect(action.slotPin == Self.monday)
        #expect(action.payload?.scheduledFor == Self.monday)
    }

    @Test("a server push keeps its own slot and sends no pin")
    func serverPush() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let action = NotificationService.doseAction(
            userInfo: ["medicationId": "m1", "eventType": "MEDICATION_REMINDER", "scheduledFor": "2026-11-23T07:00:00.000Z"],
            deliveredAt: Self.monday.addingTimeInterval(30), deviceTimeZone: newYork, accountTimeZone: Self.berlin
        )
        #expect(action.payload?.scheduledFor == Self.monday)
        #expect(action.slotPin == nil)
    }

    @Test("a snoozed banner keeps its pin")
    @MainActor
    func snoozedBanner() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let first = NotificationService.doseAction(
            userInfo: ["medicationId": "m1", "eventType": "MEDICATION_REMINDER", "speziScheduled": true],
            deliveredAt: Self.at(23, 8, zone: newYork), deviceTimeZone: newYork, accountTimeZone: Self.berlin
        )
        let request = NotificationService.buildMedicationSnoozeRequest(payload: first.payload, plannedSlot: first.slotPin)
        let second = NotificationService.doseAction(
            userInfo: request.content.userInfo,
            deliveredAt: Self.at(23, 8, 15, zone: newYork), deviceTimeZone: newYork, accountTimeZone: Self.berlin
        )
        #expect(second.slotPin == Self.monday)
        #expect(second.payload?.scheduledFor == Self.monday)
    }

    @Test("a reopened dose rings at its wall-clock time where the phone is")
    func reopened() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let slot = MedicationReminderReopen.Slot(medicationId: "m1", scheduledAt: Self.monday)
        // 09:00 in Berlin, 03:00 in New York: the reminder still lies ahead.
        let plan = MedicationReminderReopen.plan(
            resolved: [], open: [slot], silenced: [slot], armed: [], now: Self.at(23, 9),
            clock: .init(account: Self.berlin, device: newYork)
        )
        #expect(plan.schedule == [slot])
    }
}

// MARK: - The day of the flight

extension PlannedSlotTravelTests {
    /// Where Monday's dose rings after a flight from Berlin that the phone
    /// noticed at `arrival`: its time there if that was still to come, else
    /// its time at home if that was. `nil`: it had rung at home before.
    private static func ring(of slot: Date, in device: TimeZone, arrival: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = device
        let there = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 8))!
        if there > arrival { return there }
        return slot > arrival ? slot : nil
    }

    private static let destinations = ["Europe/Helsinki", "Asia/Bangkok", "Pacific/Auckland", "Europe/London"]

    @Test("landed before, during or after the dose's time: every open dose has rung or still rings, once", arguments: cases, destinations)
    @MainActor
    func landingDay(_ test: Case, zone: String) throws {
        let device = try #require(TimeZone(identifier: zone))
        let medication = Self.medication(test)
        for arrivalHour in -14 ... 12 {
            let arrival = Self.at(23, 0).addingTimeInterval(Double(arrivalHour) * 3600)
            let travels = [MedicationReminderClock.Travel(at: arrival, from: Self.berlin)]
            let ring = Self.ring(of: Self.monday, in: device, arrival: arrival)
            for wait in [0, 1800, 6 * 3600.0] {
                let now = arrival.addingTimeInterval(wait)
                // Only a plan that has Monday's dose at all.
                guard test.name != "monthly on the 31st" else { continue }
                let expected = ring.map { $0 > now } ?? false

                let alarms = CriticalMedAlarmRouting.plannedAlarms(
                    for: medication, now: now, timeZone: Self.berlin, deviceTimeZone: device, travels: travels
                )
                let rings = alarms.compactMap { plan -> Date? in
                    switch plan {
                    case let .fixed(at, slot): return slot == Self.monday ? at : nil
                    case let .weekly(slot):
                        var calendar = Calendar(identifier: .gregorian)
                        calendar.timeZone = device
                        let next = CriticalMedAlarmService.nextFireInstant(
                            hour: slot.hour, minute: slot.minute, weekdays: slot.weekdays, now: now, calendar: calendar
                        )
                        let clock = MedicationReminderClock(account: Self.berlin, device: device)
                        return clock.slot(ringing: next) == Self.monday ? next : nil
                    }
                }
                #expect(rings.count == (expected ? 1 : 0), "alarm, landed \(arrival), planned \(now): \(rings)")
                if expected, let first = rings.first, let ring { #expect(abs(first.timeIntervalSince(ring)) <= 60) }

                let banners = MedicationsSchedulerModule.projections(
                    for: medication, now: now, clock: .init(account: Self.berlin, device: device, travels: travels)
                )
                let single = banners.filter { $0.accountSlot == Self.monday }
                let repeats = banners.contains { $0.schedule.recurrence != nil }
                let isHomeRing = ring == Self.monday && !Self.isSameClock(device)
                #expect(single.count == (expected && (!repeats || isHomeRing) ? 1 : 0), "banner, landed \(arrival), planned \(now)")
                for banner in single {
                    #expect(banner.schedule.start > now)
                }
            }
        }
    }

    private static func isSameClock(_ zone: TimeZone) -> Bool {
        zone.secondsFromGMT(for: monday) == berlin.secondsFromGMT(for: monday)
    }

    @Test("Bangkok at 10:00: the dose of 08:00 rings at 14:00 and is booked on its own slot", arguments: cases)
    func bangkok(_ test: Case) throws {
        guard test.name != "monthly on the 31st" else { return }
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        let now = Self.at(23, 10, zone: bangkok)
        let travels = [MedicationReminderClock.Travel(at: now, from: Self.berlin)]
        let medication = Self.medication(test)
        let plan = { (resolved: [MedicationReminderCompletion.ResolvedSlot]) in
            CriticalMedAlarmRouting.plannedAlarms(
                for: medication, now: now, timeZone: Self.berlin, resolvedSlots: resolved, deviceTimeZone: bangkok, travels: travels
            )
        }
        #expect(plan([]).contains(.fixed(at: Self.at(23, 14, zone: bangkok), slot: Self.monday)))
        let taken = plan([.init(medicationId: "m1", scheduledAt: Self.monday)])
        #expect(!taken.contains { if case let .fixed(_, slot) = $0 { slot == Self.monday } else { false } }, "taken on the plane")
        let booking = MedicationReminderSlot.booking(
            deliveredAt: Self.at(23, 14, zone: bangkok), plannedSlot: Self.monday, deviceTimeZone: bangkok, accountTimeZone: Self.berlin
        )
        #expect(booking.pin == Self.monday)
    }

    @Test("who lives in Bangkok is reminded at 08:00 there and not a second time", arguments: cases)
    @MainActor
    func noTripNoSecondReminder(_ test: Case) throws {
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        let medication = Self.medication(test)
        for hour in [9, 10, 13] {
            let now = Self.at(23, hour, zone: bangkok)
            let alarms = CriticalMedAlarmRouting.plannedAlarms(for: medication, now: now, timeZone: Self.berlin, deviceTimeZone: bangkok)
            #expect(!alarms.contains { if case let .fixed(_, slot) = $0 { slot == Self.monday } else { false } })
            let banners = MedicationsSchedulerModule.projections(
                for: medication, now: now, clock: .init(account: Self.berlin, device: bangkok)
            )
            #expect(!banners.contains { $0.accountSlot == Self.monday })
        }
    }

    @Test("a flight with a stop: the dose skipped by the first leg is not lost on the second")
    func twoLegs() throws {
        let dubai = try #require(TimeZone(identifier: "Asia/Dubai"))
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        let clock = MedicationReminderClock(account: Self.berlin, device: bangkok, travels: [
            .init(at: Self.at(23, 6), from: Self.berlin), .init(at: Self.at(23, 7, 30), from: dubai)
        ])
        #expect(clock.rings(for: Self.monday) == Self.monday)
        let evening = Self.at(23, 20)
        #expect(clock.rings(for: evening) == Self.at(23, 20, zone: bangkok))
    }

    @Test("08:00 and 14:00: the skipped dose and the regular one both ring in Bangkok, and one taken silences only itself")
    @MainActor
    func twoDosesAtOneInstant() throws {
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        let times = [TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 14, minute: 0)]
        let medication = Medication(
            id: "m1", name: "Med", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(cadence: .daily, timesOfDay: times, windowStart: times[0])]),
            notificationsEnabled: true, active: true, startsOn: Self.day("2026-11-09"), endsOn: Self.day("2026-12-05")
        )
        let now = Self.at(23, 10, zone: bangkok)
        let clock = MedicationReminderClock(account: Self.berlin, device: bangkok, travels: [.init(at: now, from: Self.berlin)])
        let afternoon = Self.at(23, 14)
        let banners = MedicationsSchedulerModule.projections(for: medication, now: now, clock: clock)
            .filter { $0.schedule.start < now.addingTimeInterval(6 * 3600) }
        #expect(Set(banners.compactMap(\.accountSlot)) == [Self.monday, afternoon])
        #expect(Set(banners.map(\.schedule.start)).count == 2)

        let events = banners.enumerated().map { index, banner in
            MedicationReminderCompletion.ReminderEvent(
                index: index, medicationId: "m1", start: banner.schedule.start, plannedSlot: banner.accountSlot
            )
        }
        for slot in [Self.monday, afternoon] {
            let picks = MedicationReminderCompletion.eventsToComplete(
                events: events, slots: [.init(medicationId: "m1", scheduledAt: slot)],
                deviceTimeZone: bangkok, accountTimeZone: Self.berlin
            )
            #expect(picks.map { banners[$0].accountSlot } == [slot])
        }
    }

    @Test("a reminder planned before the flight is still silenced when its dose is taken after it")
    func plannedBeforeSilencedAfter() throws {
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        let planned = MedicationReminderCompletion.ReminderEvent(
            index: 0, medicationId: "m1", start: Self.monday, plannedSlot: Self.monday
        )
        let picks = MedicationReminderCompletion.eventsToComplete(
            events: [planned], slots: [.init(medicationId: "m1", scheduledAt: Self.monday)],
            deviceTimeZone: bangkok, accountTimeZone: Self.berlin
        )
        #expect(picks == [0])
    }

    @Test("the trip is written down once, outlives the process and is forgotten after two days")
    func history() throws {
        let name = "zone-history-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let bangkok = try #require(TimeZone(identifier: "Asia/Bangkok"))
        let start = Self.at(22, 12)
        #expect(DeviceZoneHistory.travels(to: Self.berlin, now: start, defaults: defaults).isEmpty, "the first plan knows no trip")
        #expect(DeviceZoneHistory.travels(to: Self.berlin, now: start.addingTimeInterval(60), defaults: defaults).isEmpty)
        let landed = Self.at(23, 4)
        let trip = [MedicationReminderClock.Travel(at: landed, from: Self.berlin)]
        #expect(DeviceZoneHistory.travels(to: bangkok, now: landed, defaults: defaults) == trip)
        #expect(DeviceZoneHistory.travels(to: bangkok, now: landed.addingTimeInterval(3600), defaults: defaults) == trip)
        #expect(DeviceZoneHistory.travels(to: bangkok, now: landed.addingTimeInterval(49 * 3600), defaults: defaults).isEmpty)
    }
}

// swiftlint:enable force_unwrapping
