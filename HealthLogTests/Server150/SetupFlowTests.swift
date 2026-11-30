import Foundation
@testable import HealthLog
import Testing

// Server 1.50, feature `setup.resolved-state` (#203): `GET /api/setup`
// says where a person's setup stands. The app resumes on `currentStep`, maps
// each screen id to a native screen, skips an id it does not know and sends
// every answer through `PATCH /api/onboarding/answers`. Without the key the
// setup runs as before.

@Suite("Server 1.50: the setup state on the wire")
struct SetupStateDecodingTests {
    @Test("the state decodes as the server answers it; instance null is not read")
    func decodes() throws {
        let state = try SetupFixtures.decode(SetupFixtures.meOnUnits)
        #expect(state.person.status == .pending)
        #expect(state.person.currentStep == "units")
        #expect(state.person.segments.map(\.id) == ["you", "sources", "reminders", "ai"])
        #expect(state.person.screens.map(\.id) == ["who", "areas", "units", "sources", "reminders", "ai"])
        #expect(state.person.screens.first?.status == .done)
        #expect(state.person.planned)
        #expect(state.person.cardShown)
        #expect(!state.person.cardDismissed)
        #expect(state.person.tasks.map(\.id).first == "resume")
        #expect(state.person.tasks.count == 8)
        #expect(state.offers.relay == .undecided)
        #expect(state.offers.ai)
    }

    @Test("a task carries status, value, deadline and count")
    func taskFields() throws {
        let state = try SetupFixtures.decode(SetupFixtures.meOnUnits)
        let factor = try #require(state.person.tasks.first { $0.id == "second-factor" })
        #expect(factor.status == .warning)
        #expect(factor.deadline != nil)
        #expect(!factor.isSettled)
        let coach = try #require(state.person.tasks.first { $0.id == "coach" })
        #expect(coach.status == .declined)
        #expect(coach.value == "off")
        #expect(coach.isSettled)
        let json = #"{"id":"services","status":"done","value":null,"deadline":null,"count":{"done":2,"total":3}}"#
        let group = try JSONDecoder.hlDefault.decode(SetupState.TaskRow.self, from: Data(json.utf8))
        #expect(group.count == SetupState.TaskRow.Count(done: 2, total: 3))
    }

    @Test("ids and words this build does not know decode and are kept or fall back")
    func tolerant() throws {
        let json = """
        {"person":{"status":"paused","currentStep":"consent-2027","segments":[
          {"id":"legal","screens":[{"id":"consent-2027","status":"waiting"}]}],
          "planned":true,"cardShown":false,"cardDismissed":true,
          "tasks":[{"id":"new-task","status":"blocked","value":"soon","deadline":null,"count":null}]},
         "instance":null,"offers":{"relay":"later","ai":false}}
        """
        let state = try SetupFixtures.decode(json)
        #expect(state.person.status == .unknown)
        #expect(state.person.currentStep == "consent-2027")
        #expect(state.person.screens.first?.status == .unknown)
        #expect(state.person.tasks.first?.status == .unknown)
        #expect(state.person.cardDismissed)
        #expect(state.offers.relay == .unknown)
    }

    @Test("each answer encodes exactly the fields its step takes")
    func answerBodies() throws {
        func body(_ answer: SetupAnswer) throws -> NSDictionary {
            let data = try JSONEncoder.hlDefault.encode(answer)
            return try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
        #expect(try body(.who(recordTarget: "both")) == ["step": "who", "recordTarget": "both"])
        #expect(try body(.areas(["glucose", "sleep"])) == ["step": "areas", "areas": ["glucose", "sleep"]])
        #expect(try body(.units(unitPreference: "metric", glucoseUnit: nil, timezone: "Europe/Berlin"))
            == ["step": "units", "units": ["unitPreference": "metric", "timezone": "Europe/Berlin"]])
        #expect(try body(.units(unitPreference: "imperial", glucoseUnit: "mmol/L", timezone: nil))
            == ["step": "units", "units": ["unitPreference": "imperial", "glucoseUnit": "mmol/L"]])
        #expect(try body(.sources(["apple-health"])) == ["step": "sources", "sources": ["apple-health"]])
        #expect(try body(.reminders) == ["step": "reminders"])
        #expect(try body(.ai) == ["step": "ai"])
        #expect(try body(.skipped(step: "ai")) == ["step": "ai", "status": "skipped"])
        // The profile screen confirms; an existing profile is named.
        #expect(try body(.confirm(managedRecordId: nil)) == ["step": "confirm"])
        #expect(try body(.confirm(managedRecordId: "rec_1")) == ["step": "confirm", "managedRecordId": "rec_1"])
        let patch = try JSONEncoder.hlDefault.encode(SetupPatchRequest(cardDismissed: true))
        #expect(try JSONSerialization.jsonObject(with: patch) as? NSDictionary == ["cardDismissed": true])
    }
}

@Suite("Server 1.50: where the setup resumes")
struct SetupFlowPlanTests {
    typealias Plan = SetupFlowPlan

    @Test("the walk begins on the server's current step")
    func resumesOnCurrentStep() {
        for (current, expected) in [
            ("who", Plan.NativeScreen.who), ("areas", .areas), ("units", .units),
            ("sources", .sources), ("reminders", .reminders), ("ai", .ai), ("profile", .profile)
        ] {
            let person = SetupFixtures.person(current: current, segments: SetupFixtures.ownWithCoach + [("profile", ["profile"])])
            #expect(Plan.entryScreen(person: person, includesHealthKit: true, owesDeviceScreens: false) == expected)
        }
    }

    @Test("a screen this device still owes comes first; one ahead never moves the start back")
    func deviceScreens() {
        let onAI = SetupFixtures.person(current: "ai", segments: SetupFixtures.ownWithCoach)
        #expect(Plan.entryScreen(person: onAI, includesHealthKit: true, owesDeviceScreens: true) == .sources)
        #expect(Plan.entryScreen(person: onAI, includesHealthKit: false, owesDeviceScreens: true) == .reminders)
        #expect(Plan.entryScreen(person: onAI, includesHealthKit: true, owesDeviceScreens: false) == .ai)
        let onUnits = SetupFixtures.person(current: "units", segments: SetupFixtures.ownWithCoach)
        #expect(Plan.entryScreen(person: onUnits, includesHealthKit: true, owesDeviceScreens: true) == .units)
    }

    @Test("an unknown screen id is skipped and nothing is written for it")
    func unknownScreens() {
        let segments = [("you", ["who", "consent-2027", "areas"]), ("sources", ["sources"])]
        let person = SetupFixtures.person(current: "consent-2027", segments: segments)
        #expect(Plan.mapping(for: "consent-2027", includesHealthKit: true) == .skipped)
        #expect(Plan.entryScreen(person: person, includesHealthKit: true, owesDeviceScreens: false) == .areas)
        #expect(Plan.nextScreen(after: .who, person: person, includesHealthKit: true) == .areas)
        #expect(Plan.previousScreen(before: .areas, person: person, includesHealthKit: true) == .who)
        #expect(Plan.passedScreens(after: .who, person: person, includesHealthKit: true).isEmpty)
    }

    @Test("profile and ai show only when the server lists them")
    func conditionalScreens() {
        let without = SetupFixtures.person(current: "reminders", segments: SetupFixtures.ownWithoutCoach)
        #expect(Plan.nextScreen(after: .reminders, person: without, includesHealthKit: true) == nil)
        let with = SetupFixtures.person(current: "reminders", segments: SetupFixtures.ownWithCoach)
        #expect(Plan.nextScreen(after: .reminders, person: with, includesHealthKit: true) == .ai)
        // "Someone I look after": the flow ends on the profile screen, so
        // it never ends unconfirmed. An own record has no such screen.
        let managed = SetupFixtures.person(
            current: "profile",
            segments: [("you", ["who", "areas", "units"]), ("profile", ["profile"])]
        )
        #expect(Plan.mapping(for: "profile", includesHealthKit: true) == .native(.profile))
        #expect(Plan.nextScreen(after: .units, person: managed, includesHealthKit: true) == .profile)
        #expect(Plan.nextScreen(after: .profile, person: managed, includesHealthKit: true) == nil)
        #expect(Plan.entryScreen(person: managed, includesHealthKit: true, owesDeviceScreens: false) == .profile)
        #expect(Plan.nextScreen(after: .ai, person: with, includesHealthKit: true) == nil)
    }

    @Test("a device without Apple Health passes the data sources on the ledger")
    func sourcesWithoutHealthKit() {
        let person = SetupFixtures.person(current: "units", segments: SetupFixtures.ownWithCoach)
        #expect(Plan.mapping(for: "sources", includesHealthKit: false) == .passed)
        #expect(Plan.nextScreen(after: .units, person: person, includesHealthKit: false) == .reminders)
        #expect(Plan.passedScreens(after: .units, person: person, includesHealthKit: false) == ["sources"])
        #expect(Plan.passedScreens(after: .units, person: person, includesHealthKit: true).isEmpty)
    }

    @Test("the progress display is the server's segments; the count holds for the flow")
    func progress() {
        let person = SetupFixtures.person(current: "who", segments: SetupFixtures.ownWithCoach)
        let onWho = Plan.progress(person: person, current: .who)
        #expect(onWho.map(\.id) == ["you", "sources", "reminders", "ai"])
        #expect(onWho.map(\.fraction) == [1.0 / 3.0, 0, 0, 0])
        #expect(Plan.progress(person: person, current: .units).map(\.fraction) == [1, 0, 0, 0])
        #expect(Plan.progress(person: person, current: .reminders).map(\.fraction) == [1, 1, 1, 0])
        #expect(Plan.position(person: person, current: .reminders).position == 3)
        #expect(Plan.position(person: person, current: .reminders).total == 4)
    }

    @Test("with firstRunOwed the server decides who walks the flow, whatever the app's own read says")
    func firstRunOwed() {
        let unplanned = SetupFixtures.person(current: "who", segments: SetupFixtures.ownWithCoach, planned: false)
        let planned = SetupFixtures.person(current: "reminders", segments: SetupFixtures.ownWithCoach)
        for complete in [true, false, nil] as [Bool?] {
            #expect(Plan.walksServerFlow(person: unplanned, firstRunOwed: true, accountSetupComplete: complete))
            #expect(!Plan.walksServerFlow(person: unplanned, firstRunOwed: false, accountSetupComplete: complete))
            #expect(!Plan.walksServerFlow(person: planned, firstRunOwed: false, accountSetupComplete: complete))
        }
        // Nothing to resume on is nothing to walk, even when owed.
        let done = SetupFixtures.person(current: nil, segments: SetupFixtures.ownWithCoach, status: .done)
        #expect(!Plan.walksServerFlow(person: done, firstRunOwed: true, accountSetupComplete: false))
    }

    @Test("without firstRunOwed the app's own rule stands: a planned flow resumes, an older account is not sent back")
    func fallbackRule() {
        let planned = SetupFixtures.person(current: "reminders", segments: SetupFixtures.ownWithCoach)
        #expect(Plan.walksServerFlow(person: planned, firstRunOwed: nil, accountSetupComplete: true))
        #expect(Plan.walksServerFlow(person: planned, firstRunOwed: nil, accountSetupComplete: nil))
        let unplanned = SetupFixtures.person(current: "who", segments: SetupFixtures.ownWithCoach, planned: false)
        #expect(Plan.walksServerFlow(person: unplanned, firstRunOwed: nil, accountSetupComplete: false))
        #expect(!Plan.walksServerFlow(person: unplanned, firstRunOwed: nil, accountSetupComplete: true))
        #expect(!Plan.walksServerFlow(person: unplanned, firstRunOwed: nil, accountSetupComplete: nil))
    }

    @Test("firstRunOwed decodes beside person or inside it; absent is no statement")
    func firstRunOwedOnTheWire() throws {
        #expect(try SetupFixtures.decode(SetupFixtures.meOnUnits).firstRunOwed == nil)
        let top = SetupFixtures.meOnUnits.replacingOccurrences(
            of: "\"instance\": null,",
            with: "\"instance\": null, \"firstRunOwed\": true,"
        )
        #expect(try SetupFixtures.decode(top).firstRunOwed == true)
        let inner = SetupFixtures.meOnUnits.replacingOccurrences(
            of: "\"planned\": true,",
            with: "\"planned\": true, \"firstRunOwed\": false,"
        )
        #expect(try SetupFixtures.decode(inner).firstRunOwed == false)
    }

    @Test("without the key nothing changes: the key decides, never a version")
    func withoutKey() {
        #expect(!OnboardingFlow.setupKeyIsOpen(features: [], remembered: true))
        #expect(!OnboardingFlow.setupKeyIsOpen(features: ["daily.asks"], remembered: true))
        #expect(!OnboardingFlow.setupKeyIsOpen(features: nil, remembered: false))
        #expect(OnboardingFlow.setupKeyIsOpen(features: nil, remembered: true))
        #expect(OnboardingFlow.setupKeyIsOpen(features: ["setup.resolved-state"], remembered: false))
        // The app's own route does not know the server's step.
        #expect(!OnboardingFlow.activeRoute().contains(.serverSetup))
        #expect(!OnboardingFlow.activeRoute(setupScope: .deviceLocalOnly).contains(.serverSetup))
        #expect(OnboardingFlow.Step.serverSetup.scope == .transient)
        #expect(!OnboardingFlow.Step.serverSetup.isPreAuthentication)
        #expect(OnboardingFlow.accountSetupComplete(for: .authenticatedShell) == true)
        #expect(OnboardingFlow.accountSetupComplete(for: .setup) == false)
        #expect(OnboardingFlow.accountSetupComplete(for: .retryCompletionLookup) == nil)
    }

    @Test("the remembered key is read from the last version answer; unknown is closed")
    func rememberedKey() throws {
        let name = "setup150.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!SetupFeature.isOpen(defaults: defaults))
        defaults.set(["daily.asks", SetupFeature.key], forKey: KnownServerVersion.capabilitiesDefaultsKey)
        #expect(SetupFeature.isOpen(defaults: defaults))
    }
}

@Suite("Server 1.50: one walk through the setup flow")
@MainActor
struct SetupFlowModelTests {
    private func state(current: String?, status: SetupState.FlowStatus = .pending) -> SetupState {
        SetupState(person: SetupFixtures.person(current: current, segments: SetupFixtures.ownWithCoach, status: status))
    }

    @Test("an answer is written, the state read again, and the next screen is the server's")
    func answersAndAdvances() async {
        let spy = SetupTransportSpy(states: [state(current: "sources")], ledger: SetupFixtures.ledger(areas: ["glucose"]))
        let model = SetupFlowModel(transport: spy, includesHealthKit: true)
        #expect(await model.begin(state: state(current: "units"), owesDeviceScreens: false))
        #expect(model.screen == .units)
        #expect(model.ledger.needs.areas == ["glucose"])
        await model.submit(.units(unitPreference: "metric", glucoseUnit: "mg/dL", timezone: "Europe/Berlin"))
        #expect(model.screen == .sources)
        #expect(!model.isFinished)
        #expect(await spy.calls == ["GET /api/auth/me", "PATCH answers units", "GET /api/setup"])
    }

    @Test("after the data sources the app sends nothing but the answer: the server confirms")
    func serverConfirms() async {
        let spy = SetupTransportSpy(states: [state(current: "reminders")])
        let model = SetupFlowModel(transport: spy, includesHealthKit: true)
        await model.begin(state: state(current: "sources"), owesDeviceScreens: false)
        await model.submit(.sources(["apple-health"]))
        #expect(model.screen == .reminders)
        #expect(await spy.calls == ["GET /api/auth/me", "PATCH answers sources", "GET /api/setup"])
    }

    @Test("a device without Apple Health passes the data sources on the way, and nothing more")
    func passesSourcesWithoutHealthKit() async {
        let spy = SetupTransportSpy(states: [state(current: "sources"), state(current: "reminders")])
        let model = SetupFlowModel(transport: spy, includesHealthKit: false)
        await model.begin(state: state(current: "units"), owesDeviceScreens: false)
        await model.submit(.skipped(step: "units"))
        #expect(model.screen == .reminders)
        #expect(await spy.calls == [
            "GET /api/auth/me", "PATCH answers units skipped", "GET /api/setup",
            "PATCH answers sources skipped", "GET /api/setup"
        ])
    }

    @Test("the last answer ends the walk; no done step is sent")
    func finishes() async {
        let spy = SetupTransportSpy(states: [state(current: nil, status: .done)])
        let model = SetupFlowModel(transport: spy, includesHealthKit: true)
        await model.begin(state: state(current: "ai"), owesDeviceScreens: false)
        #expect(model.screen == .ai)
        await model.submit(.skipped(step: "ai"))
        #expect(model.isFinished)
        #expect(model.screen == nil)
        #expect(await spy.calls == ["GET /api/auth/me", "PATCH answers ai skipped", "GET /api/setup"])
    }

    @Test("a failed write keeps the screen and says so; nothing is skipped")
    func failureStays() async {
        let spy = SetupTransportSpy(states: [state(current: "areas")], failure: .offline)
        let model = SetupFlowModel(transport: spy, includesHealthKit: true)
        await model.begin(state: state(current: "who"), owesDeviceScreens: false)
        await model.submit(.who(recordTarget: "me"))
        #expect(model.screen == .who)
        #expect(model.error == .offline)
        #expect(!model.isFinished)
        #expect(!model.isWorking)
    }

    @Test("back leads to the screen before, never before the first")
    func back() async {
        let model = SetupFlowModel(transport: SetupTransportSpy(), includesHealthKit: true)
        await model.begin(state: state(current: "areas"), owesDeviceScreens: false)
        #expect(model.canGoBack)
        model.goBack()
        #expect(model.screen == .who)
        #expect(!model.canGoBack)
    }

    @Test("no native screen left: the walk does not begin")
    func nothingToShow() async {
        let future = SetupState(person: SetupFixtures.person(
            current: "consent-2027",
            segments: [("you", ["who", "areas", "units"]), ("legal", ["consent-2027"])]
        ))
        let model = SetupFlowModel(transport: SetupTransportSpy(), includesHealthKit: true)
        #expect(await model.begin(state: future, owesDeviceScreens: false) == false)
        #expect(model.screen == nil)
    }

    @Test("someone I look after: the profile screen answers confirm, so the flow never ends unconfirmed")
    func profileConfirms() async {
        let segments = [("you", ["who", "areas", "units"]), ("profile", ["profile"])]
        let onProfile = SetupState(person: SetupFixtures.person(current: "profile", segments: segments))
        let done = SetupState(person: SetupFixtures.person(current: nil, segments: segments, status: .done))
        let spy = SetupTransportSpy(states: [done])
        let model = SetupFlowModel(transport: spy, includesHealthKit: true)
        #expect(await model.begin(state: onProfile, owesDeviceScreens: false))
        #expect(model.screen == .profile)
        await model.submit(.confirm(managedRecordId: nil))
        #expect(model.isFinished)
        #expect(await spy.calls == ["GET /api/auth/me", "PATCH answers confirm", "GET /api/setup"])
    }

    @Test("the units screen asks for the glucose unit only with glucose among the areas")
    func unitsScreen() {
        #expect(SetupUnitsStep.asksGlucose(areas: ["sleep", "glucose"]))
        #expect(!SetupUnitsStep.asksGlucose(areas: ["sleep"]))
        #expect(SetupUnitsStep.unitPreference(answered: "imperial", locale: Locale(identifier: "de_DE")) == .imperial)
        #expect(SetupUnitsStep.unitPreference(answered: nil, locale: Locale(identifier: "de_DE")) == .metric)
        #expect(SetupUnitsStep.unitPreference(answered: nil, locale: Locale(identifier: "en_US")) == .imperial)
        #expect(SetupAreasStep.ordered(["sleep", "blood-pressure", "nonsense"]) == ["blood-pressure", "sleep"])
        #expect(SetupAreasStep.areas.map(\.id) == [
            "blood-pressure", "weight-body", "glucose", "sleep", "mood", "cycle", "activity", "labs", "illness"
        ])
        #expect(SetupWhoStep.targets == ["me", "someone-else", "both"])
    }
}
