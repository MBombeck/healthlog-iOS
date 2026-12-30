import Foundation
@testable import HealthLog
import Testing

// Server 1.50, what the server team answered after the pack of small
// alignments:
// 1. the consent request is shown exactly when the server says consent is
//    needed and this person could set AI up (`ai.consent.status`,
//    `ai.provider.canConfigure` on `/api/auth/me`);
// 2. the lab changes card is the account hint `labs-changes.<latestDate>`
//    (server #1644), read and written through the server;
// 3. Apple Health in the overview is the account's row, with a note of the
//    device's own where the device cannot connect it;
// 5. the hero words "next dose" by the server's one rule for overdue
//    (server #1641): the resolved dose's state or `nextDueOverdue`, never
//    `nextDueAt < now`.
// The email channel has its own suite (`EmailChannelTests`), the adherence
// figure stands with the medication page's (`MedicationDetail150Tests`).

@Suite("Server 1.50: answers to the small alignments")
@MainActor
struct Server150Pack2Tests {
    // MARK: - 1 · The consent request

    private func offered(
        _ status: AIConsentStatus?,
        canConfigure: Bool?,
        aiMode: AIMode = .none,
        coach: AICapabilityState? = nil
    ) -> Bool {
        InsightsScreen.isCoachReengageAvailable(
            consent: status.map { AIStandingConsent(status: $0, recipients: [AIConsentRecipient(via: .operatorKey, name: "OpenAI")]) },
            provider: canConfigure.map { AIProviderState(configured: true, managedBy: .server, canConfigure: $0) },
            aiMode: aiMode,
            coachCapability: coach,
            resolvedProvider: .anthropic,
            hasConsentForProvider: false
        )
    }

    @Test("needed and canConfigure: asked, whatever the Coach's own state says")
    func consentNeededAndConfigurable() {
        #expect(offered(.needed, canConfigure: true))
        // The Coach is off (the person's opt-out) and the analysis still
        // waits on consent: the old rule read the Coach's reason and stayed
        // silent.
        #expect(offered(.needed, canConfigure: true, coach: AICaps.userDisabled))
        #expect(offered(.needed, canConfigure: true, aiMode: .onDevice, coach: AICaps.userDisabled))
    }

    @Test("needed without canConfigure: not asked (somebody else's record, or AI switched off by the operator)")
    func consentNeededNotConfigurable() {
        #expect(!offered(.needed, canConfigure: false))
        #expect(!offered(.needed, canConfigure: false, coach: AICaps.consentRequired))
        // No provider block at all reads as "cannot configure".
        #expect(!offered(.needed, canConfigure: nil, coach: AICaps.consentRequired))
    }

    @Test("canConfigure without needed: not asked")
    func consentNotNeeded() {
        #expect(!offered(.notNeeded, canConfigure: true))
        #expect(!offered(.given, canConfigure: true))
    }

    @Test("a key of the person's own: the server says not_needed, and no local receipt rule asks anyway")
    func ownKey() {
        // What the old rule asked on: no receipt on this device for the
        // provider, the Coach capability reading consent_required.
        #expect(!offered(.notNeeded, canConfigure: true, coach: AICaps.consentRequired))
        #expect(!offered(.notNeeded, canConfigure: true, aiMode: .none, coach: nil))
    }

    @Test("the fields are read from ai.consent and ai.provider of /api/auth/me")
    func consentFromAuthMe() throws {
        let block = try JSONDecoder.hlDefault.decode(AIAccountBlock.self, from: Data(#"""
        {"capabilities":{"coach":{"available":false,"reason":"user_disabled","onDeviceAllowed":false},
        "briefing":{"available":false,"reason":"consent_required","onDeviceAllowed":true}},
        "provider":{"configured":true,"managedBy":"server","canConfigure":true,"responseTimeoutMs":60000},
        "consent":{"status":"needed","since":null,"recipients":[{"via":"operator_key","name":"OpenAI"}]}}
        """#.utf8))
        #expect(InsightsScreen.consentRequestWanted(consent: block.consent, provider: block.provider) == true)
        let gate = AICapabilityGate(account: block)
        #expect(gate.account?.consent?.status == .needed && gate.account?.provider?.canConfigure == true)
    }

    @Test("a server without a consent verdict keeps the rule it had")
    func consentOlderServer() {
        #expect(InsightsScreen.consentRequestWanted(consent: nil, provider: nil) == nil)
        #expect(InsightsScreen.consentRequestWanted(
            consent: AIStandingConsent(status: .unknown),
            provider: AIProviderState(configured: true, managedBy: .server, canConfigure: true)
        ) == nil)
        #expect(offered(nil, canConfigure: nil, coach: AICaps.consentRequired))
        #expect(!offered(nil, canConfigure: nil, coach: AICaps.userDisabled))
        #expect(!offered(nil, canConfigure: nil, aiMode: .online, coach: AICaps.consentRequired))
    }

    // MARK: - 2 · The lab changes card as an account hint

    private static func scratchDefaults() throws -> (UserDefaults, String) {
        let suite = "s150.pack2.\(UUID().uuidString)"
        return try (#require(UserDefaults(suiteName: suite)), suite)
    }

    private func hintsStore(_ transport: RecordingHintsTransport, open: Bool = true, defaults: UserDefaults) -> DismissedHintsStore {
        DismissedHintsStore(transport: transport, userID: { "u1" }, isOpen: { open }, defaults: defaults)
    }

    @Test("the id is labs-changes.<latestDate>; a panel without a date has none")
    func labsHintID() throws {
        #expect(try #require(LabsChangesAccountHint.hint(latestDate: "2026-11-04")).id == "labs-changes.2026-11-04")
        #expect(LabsChangesAccountHint.hint(latestDate: nil) == nil)
        #expect(LabsChangesAccountHint.hint(latestDate: "") == nil)
    }

    @Test("closing writes the panel's id to the account and counts at once")
    func labsWrites() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RecordingHintsTransport(server: [])
        let store = hintsStore(transport, defaults: defaults)
        #expect(LabsChangesAccountHint.closesOnAccount(latestDate: "2026-11-04", in: store))
        #expect(!LabsChangesAccountHint.isClosed(latestDate: "2026-11-04", in: store))
        await LabsChangesAccountHint.close(latestDate: "2026-11-04", in: store)
        #expect(await transport.changes == [["labs-changes.2026-11-04"]])
        #expect(LabsChangesAccountHint.isClosed(latestDate: "2026-11-04", in: store))
        // A newer panel is another id: its card is open.
        #expect(!LabsChangesAccountHint.isClosed(latestDate: "2026-11-20", in: store))
    }

    @Test("closed when the server lists the panel's id or the bare family; another panel's id does not count")
    func labsReads() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let byID = hintsStore(RecordingHintsTransport(server: ["labs-changes.2026-11-04"]), defaults: defaults)
        await byID.refresh()
        #expect(LabsChangesAccountHint.isClosed(latestDate: "2026-11-04", in: byID))
        #expect(!LabsChangesAccountHint.isClosed(latestDate: "2026-11-20", in: byID))

        let (other, otherSuite) = try Self.scratchDefaults()
        defer { other.removePersistentDomain(forName: otherSuite) }
        let byFamily = hintsStore(RecordingHintsTransport(server: ["labs-changes"]), defaults: other)
        await byFamily.refresh()
        #expect(LabsChangesAccountHint.isClosed(latestDate: "2026-11-04", in: byFamily))
        #expect(LabsChangesAccountHint.isClosed(latestDate: "2026-11-20", in: byFamily))
    }

    @Test("without the key nothing is asked or written, and the card offers no account close")
    func labsWithoutKey() async throws {
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RecordingHintsTransport(server: ["labs-changes.2026-11-04"])
        let store = hintsStore(transport, open: false, defaults: defaults)
        await store.refresh()
        #expect(!LabsChangesAccountHint.closesOnAccount(latestDate: "2026-11-04", in: store))
        #expect(!LabsChangesAccountHint.isClosed(latestDate: "2026-11-04", in: store))
        await LabsChangesAccountHint.close(latestDate: "2026-11-04", in: store)
        #expect(await transport.changes.isEmpty)
        #expect(await transport.reads == 0)
    }

    @Test("without a store, and without a date, the account side is silent")
    func labsWithoutStore() async throws {
        #expect(!LabsChangesAccountHint.isClosed(latestDate: "2026-11-04", in: nil))
        #expect(!LabsChangesAccountHint.closesOnAccount(latestDate: "2026-11-04", in: nil))
        await LabsChangesAccountHint.close(latestDate: nil, in: nil)
        let (defaults, suite) = try Self.scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RecordingHintsTransport(server: [])
        let store = hintsStore(transport, defaults: defaults)
        // No date on the wire: nothing to name on the account.
        #expect(!LabsChangesAccountHint.closesOnAccount(latestDate: nil, in: store))
        await LabsChangesAccountHint.close(latestDate: nil, in: store)
        #expect(await transport.changes.isEmpty)
    }

    // MARK: - 3 · Apple Health in the overview

    private typealias Presentation = IntegrationOverviewPresentation

    private static let appleHealthSetUp = IntegrationOverviewItem(
        key: "apple-health", group: "source", setUp: true, status: "active", reason: "data_arriving",
        lastAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    private static let appleHealthOffered = IntegrationOverviewItem(key: "apple-health", group: "source", setUp: false)

    @Test("a device connects Apple Health when it reads HealthKit and HealthKit has a store on it")
    func deviceRule() {
        #expect(Presentation.deviceConnectsAppleHealth(policy: .init(idiom: .phone), healthDataAvailable: true))
        #expect(!Presentation.deviceConnectsAppleHealth(policy: .init(idiom: .phone), healthDataAvailable: false))
        #expect(!Presentation.deviceConnectsAppleHealth(policy: .init(idiom: .pad), healthDataAvailable: true))
    }

    @Test("the account's row stays as sent on a device that cannot connect: same status and line, a note, no way in")
    func appleHealthSetUpWithoutDevice() {
        let item = Self.appleHealthSetUp
        // What the server decided is untouched by the device.
        #expect(Presentation.pill(item) == .connected(label: Presentation.statusWord(.active)))
        #expect(Presentation.meta(item) == .lastAt(Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(IntegrationOverview(items: [item]).setUp(.source) == [item])
        // With HealthKit: the row leads to its page, no note.
        #expect(Presentation.route(item, deviceConnectsAppleHealth: true) == .appleHealthDetail)
        #expect(!Presentation.showsDeviceNote([item], deviceConnectsAppleHealth: true))
        // Without: no connection action, and the device's note.
        #expect(Presentation.route(item, deviceConnectsAppleHealth: false) == nil)
        #expect(Presentation.showsDeviceNote([item], deviceConnectsAppleHealth: false))
    }

    @Test("not set up for the account: the row stays on the list, says the device cannot connect it, and leads nowhere")
    func appleHealthOfferedWithoutDevice() {
        let item = Self.appleHealthOffered
        let overview = IntegrationOverview(items: [item])
        #expect(overview.addable == [item])
        #expect(Presentation.addRoute(item, deviceConnectsAppleHealth: true) == .appleHealthDetail)
        #expect(Presentation.addRoute(item, deviceConnectsAppleHealth: false) == nil)
        let note = String(localized: "integration.overview.appleHealth.deviceCannotConnect")
        #expect(!note.hasPrefix("integration."))
        #expect(Presentation.addLine(item, deviceConnectsAppleHealth: false) == note)
        // Not "connect on the web": the web cannot connect Apple Health.
        #expect(note != String(localized: "integration.dawarich.webOnly"))
        #expect(Presentation.addLine(item, deviceConnectsAppleHealth: true) != note)
        // The note under the sources card belongs to a set-up row only.
        #expect(!Presentation.showsDeviceNote(overview.setUp(.source), deviceConnectsAppleHealth: false))
    }

    @Test("no other row is touched by the device")
    func otherRowsUntouched() {
        for key in ["withings", "oura", "telegram", "email", "garmin"] {
            let group = ["telegram", "email"].contains(key) ? "channel" : "source"
            let item = IntegrationOverviewItem(key: key, group: group, setUp: false)
            #expect(Presentation.route(item, deviceConnectsAppleHealth: false) == Presentation.route(item))
            #expect(Presentation.addRoute(item, deviceConnectsAppleHealth: false) == Presentation.addRoute(item))
            #expect(Presentation.addLine(item, deviceConnectsAppleHealth: false) == Presentation.addLine(item))
            #expect(!Presentation.showsDeviceNote([item], deviceConnectsAppleHealth: false))
        }
    }

    // MARK: - 5 · The next dose in the hero

    private typealias Hero = MedicationHeroSection
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private var berlin: TimeZone {
        TimeZone(identifier: "Europe/Berlin") ?? .current
    }

    private func medication(nextDueAt: Date? = nil, overdue: Bool? = nil) -> Medication {
        Medication(
            id: "m", name: "Substanz A", dose: "5 mg",
            schedule: MedicationSchedule(times: [TimeOfDay(hour: 8, minute: 0)]),
            active: true, nextDueAt: nextDueAt, nextDueOverdue: overdue
        )
    }

    /// A dose at `slot`: due an hour before, overdue an hour after, missed
    /// five hours after.
    private func dose(_ state: String?, slot: Date) -> ComplianceCurrentDose {
        ComplianceCurrentDose(
            targetAt: slot, state: state,
            dueAt: slot.addingTimeInterval(-3600),
            overdueSince: slot.addingTimeInterval(3600),
            missedAfter: slot.addingTimeInterval(5 * 3600)
        )
    }

    @Test("due: the slot lies behind, the window is open, the flag is false; the word is due, never overdue")
    func heroDue() {
        let slot = base.addingTimeInterval(-1200)
        let med = medication(nextDueAt: slot, overdue: false)
        #expect(Hero.nextWording(slot: slot, medication: med, currentDose: dose("due", slot: slot), now: base) == .due)
        // The flag alone says the same: behind without it is "due now".
        #expect(Hero.nextWording(slot: slot, medication: med, currentDose: nil, now: base) == .due)
        let line = Hero.nextLine(slot, wording: .due, now: base)
        #expect(line.contains(MedicationDosePhase.due.title))
        #expect(!line.contains(MedicationDosePhase.overdue.title))
    }

    @Test("a past nextDueAt without the flag is the slot that is due now, not a slot still to come")
    func heroPastSlotIsNext() {
        let slot = base.addingTimeInterval(-1200)
        let med = medication(nextDueAt: slot, overdue: false)
        // The slot itself is shown, not the local rule's next one.
        let local = MedicationNextDose.next(medication: med, timeZone: berlin, now: base, serverNamesDose: false)
        #expect(local != slot)
        #expect(MedicationNextDose.next(medication: med, currentDose: nil, timeZone: berlin, now: base, serverNamesDose: true) == slot)
        #expect(MedicationNextDose.next(
            medication: med, currentDose: dose("due", slot: slot), timeZone: berlin, now: base, serverNamesDose: true
        ) == slot)
        // The resolved dose is the fresher read: once it names another slot
        // (the dose was recorded since the list was read), that one stands,
        // and it is not worded from the stale row.
        let later = base.addingTimeInterval(11 * 3600)
        let moved = dose("upcoming", slot: later)
        #expect(MedicationNextDose.next(medication: med, currentDose: moved, timeZone: berlin, now: base, serverNamesDose: true) == later)
        #expect(Hero.nextWording(slot: later, medication: med, currentDose: moved, now: base) == .plain)
    }

    @Test("in_window: a dose read before its window opened turns due by its own instants, not overdue")
    func heroInWindow() {
        let slot = base.addingTimeInterval(-600)
        let med = medication(nextDueAt: slot, overdue: false)
        // Still `upcoming` on the wire, the clock has reached the window.
        #expect(Hero.livePhase(dose("upcoming", slot: slot), now: base) == .due)
        #expect(Hero.nextWording(slot: slot, medication: med, currentDose: dose("upcoming", slot: slot), now: base) == .due)
        // The edge of the window is still inside it, as on the server.
        let edge = base.addingTimeInterval(-3600)
        #expect(Hero.livePhase(dose("due", slot: edge), now: base) == .due)
    }

    @Test("overdue: by the resolved dose's state, by the clock since the read, or by the flag")
    func heroOverdue() {
        let slot = base.addingTimeInterval(-2 * 3600)
        let flagged = medication(nextDueAt: slot, overdue: true)
        #expect(Hero.nextWording(slot: slot, medication: flagged, currentDose: dose("overdue", slot: slot), now: base) == .overdue)
        // Read as `due` with the flag still false, the window closed since.
        let unflagged = medication(nextDueAt: slot, overdue: false)
        #expect(Hero.nextWording(slot: slot, medication: unflagged, currentDose: dose("due", slot: slot), now: base) == .overdue)
        // No resolved dose yet: the flag is the server's word.
        #expect(Hero.nextWording(slot: slot, medication: flagged, currentDose: nil, now: base) == .overdue)
        let line = Hero.nextLine(slot, wording: .overdue, now: base)
        #expect(line.contains(MedicationDosePhase.overdue.title))
        // An overdue dose without its three instants keeps the server's word.
        let bare = ComplianceCurrentDose(targetAt: slot, state: "overdue")
        #expect(Hero.nextWording(slot: slot, medication: unflagged, currentDose: bare, now: base) == .overdue)
    }

    @Test("a nextDueAt that lies ahead is the plain day and time")
    func heroFuture() {
        let slot = base.addingTimeInterval(5 * 3600)
        let med = medication(nextDueAt: slot, overdue: false)
        #expect(MedicationNextDose.next(medication: med, currentDose: nil, timeZone: berlin, now: base, serverNamesDose: true) == slot)
        #expect(Hero.nextWording(slot: slot, medication: med, currentDose: dose("upcoming", slot: slot), now: base) == .plain)
        #expect(Hero.nextWording(slot: slot, medication: med, currentDose: nil, now: base) == .plain)
        #expect(Hero.nextLine(slot, wording: .plain, now: base) == MedicationCard.relativeDateTime(slot, now: base))
    }

    @Test("overdue is never derived from a slot lying behind: without the flag and without an overdue state it is not said")
    func heroNeverFromThePast() {
        // Hours behind, far past any window a client could guess: still no
        // overdue without the server's word.
        let slot = base.addingTimeInterval(-9 * 3600)
        let med = medication(nextDueAt: slot, overdue: false)
        #expect(Hero.nextWording(slot: slot, medication: med, currentDose: nil, now: base) != .overdue)
        // A slot neither field speaks for (the local rule's) is plain.
        let foreign = base.addingTimeInterval(-1800)
        #expect(Hero.nextWording(slot: foreign, medication: medication(), currentDose: nil, now: base) == .plain)
        #expect(Hero.nextWording(slot: foreign, medication: med, currentDose: nil, now: base) == .plain)
        // A recorded, a missed or an unknown state of the resolved dose is
        // no "due" and no "overdue", whatever the row's flag still says.
        let near = base.addingTimeInterval(-1800)
        let flagged = medication(nextDueAt: near, overdue: true)
        for state in ["taken", "skipped", "missed", "later", nil] {
            #expect(
                Hero.nextWording(slot: near, medication: flagged, currentDose: dose(state, slot: near), now: base) == .plain,
                "\(state ?? "nil")"
            )
        }
        // Past the miss cutoff an open dose is missed, not overdue.
        let old = base.addingTimeInterval(-6 * 3600)
        #expect(Hero.livePhase(dose("overdue", slot: old), now: base) == .missed)
    }

    @Test("a due or overdue slot of today names its time alone, an older one its day too")
    func heroLine() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: base) ?? base
        let today = noon.addingTimeInterval(-2 * 3600)
        let yesterday = noon.addingTimeInterval(-20 * 3600)
        let word = MedicationDosePhase.overdue.title
        #expect(Hero.nextLine(today, wording: .overdue, now: noon, calendar: calendar) == "\(word), \(HLTimeFormat.time(today))")
        #expect(Hero.nextLine(yesterday, wording: .overdue, now: noon, calendar: calendar)
            == "\(word), \(MedicationCard.relativeDateTime(yesterday, now: noon))")
    }
}

/// A server that keeps a list and records what it was asked.
private actor RecordingHintsTransport: DismissedHintsTransport {
    private var server: [String]
    private(set) var changes: [[String]] = []
    private(set) var reads = 0

    init(server: [String]) {
        self.server = server
    }

    func list() async throws -> [String]? {
        reads += 1
        return server
    }

    func change(dismiss: [String], restore: [String]) async throws -> [String] {
        changes.append(dismiss)
        server = DismissedHints.next(server, dismiss: dismiss, restore: restore)
        return server
    }
}
