// swiftlint:disable force_unwrapping
import CryptoKit
import Foundation
@testable import HealthLog
import Testing
import UserNotifications

/// Server 1.49.0, contract 1.6: which Activities of the relay stay on this
/// device. The recording device ends its own (the server sends it no end),
/// and a start against the server's rule does not stay (device test 22.11.:
/// a medication without the opt-in, a dose 1.5 hours overdue).
@Suite("Push relay: which relay Activities stay")
struct RelayDoseActivityAuditTests {
    typealias Audit = RelayDoseActivityAudit
    typealias Started = RelayCapability.Device.StartedDose

    let slot = Date(timeIntervalSince1970: 1_795_000_000)
    var dueAt: Date {
        slot.addingTimeInterval(-30 * 60)
    }

    var overdueSince: Date {
        slot.addingTimeInterval(60 * 60)
    }

    var missedAfter: Date {
        slot.addingTimeInterval(4 * 60 * 60)
    }

    func dose(_ id: String = "m1", resolved: Bool = false, optedIn: Bool = true, at slot: Date? = nil) -> Audit.Dose {
        let slot = slot ?? self.slot
        return Audit.Dose(
            medicationId: id,
            slot: slot,
            resolved: resolved,
            liveActivityEnabled: optedIn,
            dueAt: slot.addingTimeInterval(-30 * 60),
            overdueSince: slot.addingTimeInterval(60 * 60),
            missedAfter: slot.addingTimeInterval(4 * 60 * 60)
        )
    }

    func state(_ status: HealthLogDoseContentState.Status, target: Date?) -> HealthLogDoseContentState {
        HealthLogDoseContentState(
            status: status,
            countdownTarget: target.map { Int64($0.timeIntervalSince1970) } ?? 0,
            isOverdue: status == .overdue
        )
    }

    func verdict(
        _ state: HealthLogDoseContentState,
        firstSight: Bool = false,
        assigned: Started? = nil,
        doses: [Audit.Dose],
        ledger: [ResolvedDose] = [],
        now: Date? = nil
    ) -> Audit.Verdict {
        let knowledge = Audit.Knowledge(doses: doses, resolved: ledger)
        return Audit.verdict(
            state: state,
            firstSight: firstSight,
            doses: Audit.doses(for: state, assigned: assigned, knowledge: knowledge),
            knowledge: knowledge,
            now: now ?? slot
        )
    }

    // MARK: The recording device ends its own Activity

    @Test("a due dose this device recorded ends the Activity; the open one stays")
    func ownTakeEnds() {
        let due = state(.due, target: overdueSince)
        #expect(verdict(due, doses: [dose()]) == .keep)
        #expect(verdict(due, doses: [dose(resolved: true)]) == .end(.resolved))
        let pending = state(.pending, target: dueAt)
        #expect(verdict(pending, doses: [dose(resolved: true)], now: dueAt.addingTimeInterval(-600)) == .end(.resolved))
    }

    @Test("after a relaunch the answered row has lost its window and is still found; an open dose beside it keeps the Activity")
    func answeredRowWithoutWindow() {
        let due = state(.due, target: overdueSince)
        // The app's row of a taken dose: `dueAt` stays, `overdueSince` goes.
        let taken = Audit.Dose(medicationId: "m1", slot: slot, resolved: true, dueAt: dueAt, missedAfter: missedAfter)
        #expect(verdict(due, doses: [taken]) == .end(.resolved))
        #expect(verdict(state(.overdue, target: overdueSince), doses: [taken], now: overdueSince.addingTimeInterval(60)) == .end(.resolved))
        // Another medication at the same minute is still open: it may be its dose.
        #expect(verdict(due, doses: [taken, dose("m2")]) == .keep)
        // A taken dose of another time of day is not found by this countdown.
        let morning = Audit.Dose(medicationId: "m1", slot: slot.addingTimeInterval(-8 * 3600), resolved: true)
        #expect(verdict(due, doses: [morning]) == .keep)
        // A snoozed dose that was then taken; an open row without a snooze is not it.
        let snoozed = state(.snoozed, target: slot.addingTimeInterval(20 * 60))
        #expect(verdict(snoozed, doses: [taken, dose("m2", at: slot.addingTimeInterval(-3600))]) == .end(.resolved))
    }

    @Test("the dose matched while it was open is remembered and decides once its row is gone from the countdown")
    func rememberedDoseEnds() {
        let pending = state(.pending, target: dueAt)
        let before = Audit.Knowledge(doses: [dose()])
        let remembered = Audit.doses(for: pending, assigned: nil, knowledge: before)
        #expect(remembered == [Audit.DoseKey(medicationId: "m1", slot: slot)])
        // The window moved on the server after the take; the countdown finds no row.
        let after = Audit.Knowledge(doses: [Audit.Dose(medicationId: "m1", slot: slot, resolved: true, dueAt: slot)])
        #expect(Audit.doses(for: pending, assigned: nil, knowledge: after).isEmpty)
        #expect(Audit.verdict(state: pending, firstSight: false, doses: remembered, knowledge: after, now: dueAt) == .end(.resolved))
    }

    @Test("an own write that only the ledger knows ends the Activity; another slot's entry does not")
    func ledgerEnds() {
        let due = state(.due, target: overdueSince)
        let own = ResolvedDose(
            medicationId: "m1",
            slotAt: slot.addingTimeInterval(20),
            slotId: nil,
            takenAt: slot,
            source: "IOS",
            recordedAt: slot
        )
        #expect(verdict(due, doses: [dose()], ledger: [own]) == .end(.resolved))
        let other = ResolvedDose(
            medicationId: "m1",
            slotAt: slot.addingTimeInterval(-12 * 3600),
            slotId: nil,
            takenAt: slot,
            source: "IOS",
            recordedAt: slot
        )
        #expect(verdict(due, doses: [dose()], ledger: [other]) == .keep)
    }

    @Test("the dose the server named decides, also for a slot that is no row of today")
    func assignedDose() {
        let due = state(.due, target: overdueSince)
        let started = Started(medicationId: "m1", slotInstant: slot)
        // Two medications share the minute; the server named m1.
        let rows = [dose("m1", resolved: true), dose("m2")]
        #expect(verdict(due, doses: rows) == .keep, "without the name, m2 could still be its dose")
        #expect(verdict(due, assigned: started, doses: rows) == .end(.resolved))
        // Yesterday's slot: no row, the ledger knows.
        let yesterday = Started(medicationId: "m9", slotInstant: slot.addingTimeInterval(-20 * 3600))
        let entry = ResolvedDose(
            medicationId: "m9",
            slotAt: slot.addingTimeInterval(-20 * 3600),
            slotId: nil,
            takenAt: slot,
            source: "IOS",
            recordedAt: slot
        )
        let snoozed = state(.snoozed, target: slot.addingTimeInterval(600))
        #expect(verdict(snoozed, assigned: yesterday, doses: rows) == .keep)
        #expect(verdict(snoozed, assigned: yesterday, doses: rows, ledger: [entry]) == .end(.resolved))
    }

    @Test("a started dose without a slot picks the medication's row by the countdown, never its first row")
    func assignedWithoutSlot() {
        let evening = slot.addingTimeInterval(10 * 3600)
        let rows = [dose("m1", resolved: true), dose("m1", at: evening)]
        let due = state(.due, target: evening.addingTimeInterval(3600))
        let started = Started(medicationId: "m1", slotInstant: nil)
        #expect(verdict(due, assigned: started, doses: rows, now: evening) == .keep)
    }

    // MARK: The guard against a false start

    @Test("a medication without the opt-in gets no Activity; with two at the same minute one opt-in keeps it")
    func optIn() {
        let due = state(.due, target: overdueSince)
        #expect(verdict(due, doses: [dose(optedIn: false)]) == .end(.notOptedIn))
        #expect(verdict(due, doses: [dose("m1", optedIn: false), dose("m2")]) == .keep)
        #expect(verdict(due, doses: [dose("m1", optedIn: false), dose("m2", resolved: true)]) == .end(.notOptedIn))
    }

    @Test("an Activity that arrives overdue was never started by the rule; one that turned overdue stays")
    func startedOverdue() {
        let overdue = state(.overdue, target: overdueSince)
        let now = overdueSince.addingTimeInterval(30 * 60)
        #expect(verdict(overdue, firstSight: true, doses: [dose()], now: now) == .end(.startedOverdue))
        #expect(verdict(overdue, firstSight: false, doses: [dose()], now: now) == .keep)
        // Without any knowledge the rule still holds.
        #expect(Audit.verdict(state: overdue, firstSight: true, doses: [], knowledge: nil, now: now) == .end(.startedOverdue))
    }

    @Test("a slot far outside its window ends: past missedAfter, hours behind, or due further ahead than a start reaches")
    func outsideWindow() {
        let overdue = state(.overdue, target: overdueSince)
        #expect(verdict(overdue, doses: [dose()], now: missedAfter.addingTimeInterval(-60)) == .keep)
        #expect(verdict(overdue, doses: [dose()], now: missedAfter) == .end(.outsideWindow))
        // No row, no knowledge: the fixed reach.
        #expect(Audit.verdict(
            state: overdue,
            firstSight: false,
            doses: [],
            knowledge: nil,
            now: overdueSince.addingTimeInterval(Audit.farBehind + 60)
        ) == .end(.outsideWindow))
        let pending = state(.pending, target: dueAt)
        #expect(Audit.verdict(
            state: pending,
            firstSight: true,
            doses: [],
            knowledge: nil,
            now: dueAt.addingTimeInterval(-Audit.farAhead - 60)
        ) == .end(.outsideWindow))
        #expect(Audit.verdict(
            state: pending,
            firstSight: true,
            doses: [],
            knowledge: nil,
            now: dueAt.addingTimeInterval(-90 * 60)
        ) == .keep)
    }

    @Test("nothing known, nothing matched, or an end already shown: the Activity stays")
    func keeps() {
        let due = state(.due, target: overdueSince)
        #expect(Audit.verdict(state: due, firstSight: false, doses: [], knowledge: nil, now: slot) == .keep)
        #expect(verdict(due, doses: []) == .keep)
        #expect(verdict(due, doses: [dose(resolved: true, at: slot.addingTimeInterval(5 * 3600))]) == .keep)
        #expect(verdict(state(.taken, target: nil), firstSight: true, doses: [dose(resolved: true)]) == .keep)
    }

    // MARK: Which Activity the server's name belongs to

    @Test("the named dose belongs to the Activity whose countdown points at its row, or to the only one near its slot")
    func names() {
        let started = Started(medicationId: "m1", slotInstant: slot)
        let due = state(.due, target: overdueSince)
        #expect(Audit.names(started, state: due, isOnlyActivity: false, doses: [dose()]))
        #expect(!Audit.names(started, state: due, isOnlyActivity: true, doses: [dose("m2")]), "the countdown names another dose")
        #expect(Audit.names(started, state: due, isOnlyActivity: true, doses: []))
        #expect(!Audit.names(started, state: due, isOnlyActivity: false, doses: []))
        let later = state(.due, target: slot.addingTimeInterval(5 * 3600))
        #expect(!Audit.names(started, state: later, isOnlyActivity: true, doses: []), "a later dose never takes the earlier name")
        #expect(!Audit.names(nil, state: due, isOnlyActivity: true, doses: [dose()]))
    }

    // MARK: First sight, and the update path

    @Test("update path: what runs when the build first keeps the ids counts as seen; a later start is new once")
    func sightings() throws {
        let defaults = try #require(UserDefaults(suiteName: "relay.sightings.\(UUID().uuidString)"))
        let sightings = RelayDoseActivitySightings(defaults: defaults)
        // An installation that updated with an Activity running.
        #expect(!sightings.isFirstSight(of: "a", running: ["a"]))
        #expect(sightings.isFirstSight(of: "b", running: ["a", "b"]))
        #expect(!sightings.isFirstSight(of: "b", running: ["a", "b"]))
        // A relaunch: a new value, the same file.
        #expect(!RelayDoseActivitySightings(defaults: defaults).isFirstSight(of: "a", running: ["a", "b"]))
        // Ended Activities are forgotten.
        #expect(sightings.isFirstSight(of: "c", running: ["c"]))
        #expect(defaults.stringArray(forKey: RelayDoseActivitySightings.defaultsKey) == ["c"])
    }

    // MARK: Today's rows as the audit reads them

    @Test("the app's rows: resolved by status or server state, opt-in only from a known false")
    func knowledgeFromStore() {
        let window = ServerDoseState(state: "due", dueAt: dueAt, overdueSince: overdueSince, slotInstant: slot, missedAfter: missedAfter)
        let intakes = [
            MedicationIntake(id: "i1", medicationId: "m1", scheduledAt: slot.addingTimeInterval(5), status: .pending, doseState: window),
            MedicationIntake(id: "i2", medicationId: "m2", scheduledAt: slot, status: .taken),
            MedicationIntake(
                id: "i3",
                medicationId: "m3",
                scheduledAt: slot,
                status: .pending,
                doseState: ServerDoseState(state: "missed")
            ),
            MedicationIntake(id: "i4", medicationId: "gone", scheduledAt: slot, status: .pending)
        ]
        let medications = [
            Self.medication("m1", liveActivity: false),
            Self.medication("m2", liveActivity: true),
            Self.medication("m3", liveActivity: nil)
        ]
        let knowledge = AppContainer.relayActivityKnowledge(intakes: intakes, medications: medications, resolved: [])
        #expect(knowledge.doses.map(\.resolved) == [false, true, true, false])
        #expect(knowledge.doses.map(\.liveActivityEnabled) == [false, true, true, true])
        #expect(knowledge.doses[0].slot == slot, "the server's slot, not the planned time")
        #expect(knowledge.doses[0].missedAfter == missedAfter)
    }

    static func medication(_ id: String, liveActivity: Bool?) -> Medication {
        Medication(
            id: id,
            name: "Med \(id)",
            dose: "1",
            schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)]),
            liveActivityEnabled: liveActivity
        )
    }
}

/// Server 1.49.0, contract 1.5: the sealed test push, the relay test, the
/// slot of a reminder and the new security kind.
@Suite("Push relay: templates of server 1.49.0")
struct RelayTemplates149Tests {
    let token = Data(repeating: 0x0F, count: 32)
    let sender = Curve25519.KeyAgreement.PrivateKey()
    let device = Curve25519.KeyAgreement.PrivateKey()
    let now: Int64 = 1_795_000_000

    func plaintext(type: String, extra: [String: Any] = [:]) throws -> RelayPlaintext {
        var json: [String: Any] = ["v": 1, "t": type, "id": RelayTestSealer.ulid(41), "iat": now, "exp": now + 600]
        json.merge(extra) { $1 }
        let envelope = try RelayTestSealer.seal(json, to: device.publicKey, from: sender, apnsToken: token, pushClass: .alert)
        return try RelayEnvelope.open(
            envelope,
            recipientKeys: [device],
            trustedSenders: [sender.publicKey],
            apnsToken: token,
            expectedClass: .alert,
            now: now
        )
    }

    func content(_ plaintext: RelayPlaintext, placeholderBody: String = "B") -> UNMutableNotificationContent {
        RelayNotificationRebuilder.content(for: plaintext, placeholderTitle: "P", placeholderBody: placeholderBody) { _ in "hl.secret" }
    }

    @Test("the sealed test push: a MEDICATION_REMINDER with the category and an empty d gets no dose actions")
    func sealedTestPush() throws {
        let test = try plaintext(type: "MEDICATION_REMINDER", extra: [
            "d": [String: Any](),
            "n": ["title": "Test", "body": "Push works."],
            "ui": ["category": "MEDICATION_REMINDER", "thread": "MEDICATION_REMINDER", "level": "time-sensitive", "sound": "default"]
        ])
        #expect(!RelayTemplate.isDoseReminder(test))
        #expect(RelayFollowUps.slot(of: test) == nil)
        let shown = content(test)
        #expect(shown.categoryIdentifier.isEmpty, "no Taken, Later, Skipped without a medication")
        #expect(shown.title == "Test")
        #expect(shown.interruptionLevel == .timeSensitive, "opened like a real push")
        #expect(shown.userInfo["medicationId"] == nil)
        #expect(RelayNotificationRebuilder.target(of: test) == nil)
        // Without any `d` at all, the same.
        let bare = try plaintext(type: "MEDICATION_REMINDER", extra: ["ui": ["category": "MEDICATION_REMINDER"]])
        #expect(content(bare).categoryIdentifier.isEmpty)
    }

    @Test("a real reminder keeps its actions and is matched on slotInstant, with scheduledAt as the fallback")
    func reminderSlot() throws {
        let reminder = try plaintext(type: "MEDICATION_REMINDER", extra: [
            "d": [
                "medicationId": "m1", "scheduleId": "s1", "phase": "due", "date": "2026-11-22",
                "scheduledAt": "2026-11-22T07:00:00.000Z", "slotInstant": "2026-11-22T07:00:00.000Z"
            ],
            "ui": ["category": "MEDICATION_REMINDER", "level": "time-sensitive"]
        ])
        #expect(RelayTemplate.isDoseReminder(reminder))
        #expect(content(reminder).categoryIdentifier == "hl.secret")
        let expected = try #require(ISO8601DateFormatter().date(from: "2026-11-22T07:00:00Z"))
        #expect(RelayFollowUps.slot(of: reminder)?.slot == expected)
        #expect(RelayNotificationRebuilder.userInfo(from: reminder)["scheduledFor"] as? String == "2026-11-22T07:00:00.000Z")

        // Only `slotInstant`: still a slot.
        let onlyInstant = try plaintext(type: "MEDICATION_REMINDER", extra: [
            "d": ["medicationId": "m1", "slotInstant": "2026-11-22T19:00:00.000Z"],
            "ui": ["category": "MEDICATION_REMINDER"]
        ])
        let evening = try #require(ISO8601DateFormatter().date(from: "2026-11-22T19:00:00Z"))
        #expect(RelayFollowUps.slot(of: onlyInstant)?.slot == evening)
        #expect(RelayNotificationRebuilder.userInfo(from: onlyInstant)["scheduledFor"] as? String == "2026-11-22T19:00:00.000Z")

        // Update path, a server before 1.49.0: `scheduledAt` alone, as before.
        let older = try plaintext(type: "MEDICATION_REMINDER", extra: [
            "d": ["medicationId": "m1", "scheduledAt": "2026-11-22T07:00:00.000Z"],
            "ui": ["category": "MEDICATION_REMINDER"]
        ])
        #expect(RelayFollowUps.slot(of: older)?.slot == expected)
        #expect(content(older).categoryIdentifier == "hl.secret")

        // The discreet form with `slotInstant` only.
        let discreet = try plaintext(type: "REMINDER", extra: [
            "d": ["medicationId": "m1", "slotInstant": "2026-11-22T07:00:00.000Z"],
            "ui": ["category": "REMINDER"]
        ])
        #expect(RelayTemplate.isDoseReminder(discreet))
    }

    @Test("RELAY_TEST is a known alert, passive whatever it says, with its own text or the neutral one")
    func relayTest() throws {
        let bare = try plaintext(type: "RELAY_TEST")
        #expect(RelayTemplate.isKnownAlert("RELAY_TEST"))
        let neutral = content(bare, placeholderBody: "Test notification.")
        #expect(neutral.body == "Test notification.")
        #expect(neutral.interruptionLevel == .passive)
        #expect(neutral.sound == nil)
        #expect(neutral.categoryIdentifier.isEmpty)
        #expect(neutral.userInfo["eventType"] as? String == "RELAY_TEST")
        let loud = try plaintext(type: "RELAY_TEST", extra: [
            "n": ["title": "Relay test", "body": "From your admin."],
            "ui": ["level": "time-sensitive"]
        ])
        let shown = content(loud)
        #expect(shown.title == "Relay test")
        #expect(shown.body == "From your admin.")
        #expect(shown.interruptionLevel == .passive)
    }

    @Test("device_reassigned is a security kind, also in the discreet form")
    func deviceReassigned() throws {
        let discreet = try plaintext(type: "REMINDER", extra: ["d": ["securityKind": "device_reassigned"]])
        #expect(RelayTemplate.isSecurityAlert(discreet))
        #expect(content(discreet).userInfo["url"] as? String == "/settings/security")
        let unknown = try plaintext(type: "REMINDER", extra: ["d": ["securityKind": "something_else"]])
        #expect(!RelayTemplate.isSecurityAlert(unknown))
    }
}

/// Server 1.49.0, contract 1.6: the registration entries of the Activities
/// the relay started.
extension PushRelayStoreTests {
    @Test("an Activity the relay started carries the dose the server named, its slotInstant and the statement")
    func relayStartedEntryNamesItsDose() async throws {
        let store = await turnedOnStore()
        await store.setLiveActivityUpdates(true)
        let update = Data(repeating: 0x3E, count: 32).relayHex
        let slot = Date(timeIntervalSince1970: 1_795_003_600)
        await store.noteRelayStartedActivityTokens([update], doses: [update: .init(medicationId: "m1", slotInstant: slot)])
        let json = try Self.encoded(fields: fields(store))
        let entry = try #require((json["liveActivityTokens"] as? [[String: Any]])?.first)
        #expect(entry["relayStart"] as? Bool == true)
        #expect(entry["medicationId"] as? String == "m1")
        #expect(entry["slotInstant"] != nil)
        #expect(entry["statement"] != nil)
        #expect(entry["signature"] != nil)
    }

    @Test("naming the dose later posts the registration again; an unchanged list does not")
    func relayStartedDoseReRegisters() async {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        store.liveActivityFeature = { true }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(liveActivityOffered())
        await store.setLiveActivityUpdates(true)
        let update = Data(repeating: 0x3E, count: 32).relayHex
        await store.noteRelayStartedActivityTokens([update])
        let unnamed = fields(store)
        let before = counter.value
        await store.noteRelayStartedActivityTokens([update])
        #expect(counter.value == before)
        await store.noteRelayStartedActivityTokens([update], doses: [update: .init(medicationId: "m1", slotInstant: now)])
        #expect(counter.value == before + 1)
        #expect(fields(store).fingerprint != unnamed.fingerprint, "the dedup key sees the dose")
    }

    @Test("an Activity that ended on the device leaves the list; the body then clears the server's")
    func endedActivityLeavesTheList() async throws {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        store.liveActivityFeature = { true }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(liveActivityOffered())
        await store.setLiveActivityUpdates(true)
        let update = Data(repeating: 0x3E, count: 32).relayHex
        await store.noteRelayStartedActivityTokens([update], doses: [update: .init(medicationId: "m1", slotInstant: now)])
        let running = fields(store)
        let before = counter.value
        await store.noteRelayStartedActivityTokens([], doses: [update: .init(medicationId: "m1", slotInstant: now)])
        #expect(counter.value == before + 1)
        let ended = fields(store)
        #expect(ended.relayStartedActivities.isEmpty)
        #expect(store.relayStartedActivityDoses.isEmpty)
        #expect(ended.fingerprint != running.fingerprint)
        // With the per-Activity list of the app (empty), the body says `[]`.
        var body = DeviceRegistration(
            token: "d",
            bundleId: "b",
            locale: "de-DE",
            appVersion: "1.7",
            model: "m",
            apnsToken: "aa",
            apnsEnvironment: .sandbox,
            liveActivityTokens: []
        )
        body.pushFields = ended
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        #expect((json["liveActivityTokens"] as? [Any])?.isEmpty == true)
    }

    @Test("hl-activity-v1 is signed again after eleven hours while the Activity runs, and not before")
    func activityStatementRefresh() async throws {
        let counter = Counter()
        let store = makeStore(reRegisterCount: counter)
        store.liveActivityFeature = { true }
        await store.apply(offered())
        await store.turnOn()
        _ = fields(store)
        await store.apply(liveActivityOffered())
        await store.setLiveActivityUpdates(true)
        let update = Data(repeating: 0x3E, count: 32).relayHex
        await store.noteRelayStartedActivityTokens([update])
        let first = fields(store)
        let firstIat = try #require(first.relayStartedActivities.first?.proof?.statement.iat)
        let before = counter.value
        clockBox.now = clockBox.now.addingTimeInterval(10 * 3600)
        #expect(await !store.refreshRelayActivityProofsIfDue())
        #expect(counter.value == before)
        clockBox.now = clockBox.now.addingTimeInterval(3600 + 1)
        #expect(await store.refreshRelayActivityProofsIfDue())
        #expect(counter.value == before + 1)
        let second = fields(store)
        let secondIat = try #require(second.relayStartedActivities.first?.proof?.statement.iat)
        #expect(secondIat - firstIat >= 11 * 3600)
        #expect(second.fingerprint != first.fingerprint, "the unchanged token is posted again, not deduplicated")
        #expect(await !store.refreshRelayActivityProofsIfDue(), "fresh again")
        // No Activity of the relay: nothing to refresh.
        await store.noteRelayStartedActivityTokens([])
        clockBox.now = clockBox.now.addingTimeInterval(12 * 3600)
        #expect(await !store.refreshRelayActivityProofsIfDue())
    }

    @Test("update path: without an Activity of the relay the dedup key is the one of the build before")
    func fingerprintUnchangedWithoutRelayActivities() async {
        let store = await turnedOnStore()
        await store.setLiveActivityUpdates(true)
        _ = fields(store)
        let body = fields(store)
        #expect(body.relayStartedActivities.isEmpty)
        #expect(body.fingerprint.hasSuffix("la=///"))
    }
}
