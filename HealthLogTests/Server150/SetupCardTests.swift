import Foundation
@testable import HealthLog
import Testing

// Server 1.50, feature `setup.resolved-state` (#203): the "Finish setting
// up" card lists the server's tasks with their state; each open one leads to
// where it is done; hiding the card is a write to the server.

@Suite("Server 1.50: the rows of the setup card")
@MainActor
struct SetupTaskPresentationTests {
    private func rows(native: Bool = true) throws -> [SetupTaskPresentation] {
        let state = try SetupFixtures.decode(SetupFixtures.meOnUnits)
        return SetupTaskPresentation.rows(for: state.person.tasks, resumesNatively: native) { _ in "1.12.2026" }
    }

    private func row(_ id: String, _ status: SetupState.TaskStatus, value: String? = nil) -> SetupTaskPresentation? {
        SetupTaskPresentation.row(for: SetupState.TaskRow(id: id, status: status, value: value), resumesNatively: true)
    }

    @Test("every task of the server is a row, in its order")
    func order() throws {
        #expect(try rows().map(\.id) == [
            "resume", "medication", "second-factor", "about-you", "reading", "source", "second-channel", "coach"
        ])
    }

    @Test("done, declined, open and warning read differently")
    func states() throws {
        let rows = try rows()
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        // Done.
        #expect(byID["medication"]?.tone == .settled)
        #expect(byID["medication"]?.value == String(localized: "setup.value.done"))
        // Declined: an explicit no, settled, with its value.
        #expect(byID["coach"]?.tone == .settled)
        #expect(byID["coach"]?.value == String(localized: "setup.value.off"))
        // Open.
        #expect(byID["reading"]?.tone == .open)
        #expect(byID["reading"]?.value == String(localized: "setup.value.notSetUp"))
        // Warning: the deadline, and that the server requires it.
        #expect(byID["second-factor"]?.tone == .warning)
        #expect(byID["second-factor"]?.value == String(localized: "setup.value.until \("1.12.2026")"))
        #expect(byID["second-factor"]?.detail == String(localized: "setup.task.requiredHere"))
        // "Continue setting up" is to do, in the foreground.
        #expect(byID["resume"]?.tone == .due)
        #expect(byID["resume"]?.value == String(localized: "setup.value.continue"))
        #expect(SetupCard.doneCount(rows) == 2)
    }

    @Test("the Coach without a provider is the task to add a key; with one it shows its value")
    func coach() {
        let addKey = row("coach", .todo, value: "add-key")
        #expect(addKey?.tone == .open)
        #expect(addKey?.value == String(localized: "setup.value.addKey"))
        #expect(addKey?.route == .assistant)
        #expect(row("coach", .done, value: "on")?.value == String(localized: "setup.value.on"))
        #expect(row("coach", .todo)?.value == String(localized: "setup.value.notSetUp"))
        #expect(row("second-factor", .done, value: "passkey")?.value == String(localized: "setup.value.passkey"))
        #expect(row("second-factor", .done, value: "authenticator")?.value == String(localized: "setup.value.authenticator"))
        // A word this build does not know is no value: the row reads as done.
        #expect(row("coach", .done, value: "central-account")?.value == String(localized: "setup.value.done"))
        // Each row has its own words; every other row carries none.
        #expect(row("coach", .done, value: "passkey")?.value == String(localized: "setup.value.done"))
        #expect(row("second-factor", .done, value: "on")?.value == String(localized: "setup.value.done"))
        #expect(row("medication", .done, value: "on")?.value == String(localized: "setup.value.done"))
        #expect(row("reading", .todo, value: "add-key")?.value == String(localized: "setup.value.notSetUp"))
    }

    @Test("a deadline further out is to do, not a warning; a count reads as a count")
    func deadlineAndCount() {
        let later = SetupState.TaskRow(id: "second-factor", status: .todo, deadline: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(SetupTaskPresentation.tone(for: later) == .due)
        let group = SetupState.TaskRow(id: "source", status: .todo, count: .init(done: 1, total: 3))
        #expect(SetupTaskPresentation.value(for: group) { _ in "" } == String(localized: "setup.value.count \(1) \(3)"))
    }

    @Test("a deadline reads as its day in the profile's time zone, not the device's")
    func deadlineZone() throws {
        // 1 Dec 2026, 23:30 in Berlin is already 2 Dec in Tokyo and still
        // 1 Dec in New York.
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-12-01T22:30:00Z"))
        var device = Calendar(identifier: .gregorian)
        device.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        func day(_ zone: String) throws -> DateComponents {
            let shown = try SetupTaskPresentation.profileDay(of: instant, in: #require(TimeZone(identifier: zone)), device: device)
            return device.dateComponents([.year, .month, .day], from: shown)
        }
        #expect(try day("Europe/Berlin") == DateComponents(year: 2026, month: 12, day: 1))
        #expect(try day("Asia/Tokyo") == DateComponents(year: 2026, month: 12, day: 2))
        #expect(try day("America/Los_Angeles") == DateComponents(year: 2026, month: 12, day: 1))
    }

    @Test("deadlineDate is shown as the calendar day the server sent, whatever the instant and the device say")
    func deadlineDate() throws {
        var device = Calendar(identifier: .gregorian)
        device.timeZone = try #require(TimeZone(identifier: "Pacific/Auckland"))
        // The instant alone would be 2 Dec in Auckland; the server's day is 1 Dec.
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-12-01T22:30:00Z"))
        let task = SetupState.TaskRow(
            id: "second-factor", status: .warning, deadline: instant,
            deadlineDate: "2026-12-01", deadlineTimeZone: "Europe/Berlin"
        )
        let shown = try #require(SetupTaskPresentation.deadlineDay(for: task, device: device))
        #expect(device.dateComponents([.year, .month, .day], from: shown) == DateComponents(year: 2026, month: 12, day: 1))
        // Only the date, without the instant: still a deadline.
        let dateOnly = SetupState.TaskRow(id: "second-factor", status: .todo, deadlineDate: "2026-12-24")
        #expect(SetupTaskPresentation.tone(for: dateOnly) == .due)
        #expect(SetupTaskPresentation.detail(for: dateOnly) == String(localized: "setup.task.requiredHere"))
        #expect(SetupTaskPresentation.value(for: dateOnly) { _ in "24.12." } == String(localized: "setup.value.until \("24.12.")"))
        // Not a day: the app falls back to the instant, never to a guess.
        #expect(SetupTaskPresentation.calendarDay("2026-13-40") == nil)
        #expect(SetupTaskPresentation.calendarDay("soon") == nil)
        let json = #"{"id":"second-factor","status":"todo","value":null,"deadline":null,"deadlineDate":"2026-12-24","deadlineTimeZone":"Europe/Berlin","count":null}"#
        let decoded = try JSONDecoder.hlDefault.decode(SetupState.TaskRow.self, from: Data(json.utf8))
        #expect(decoded.deadlineDate == "2026-12-24")
        #expect(decoded.deadlineTimeZone == "Europe/Berlin")
    }

    @Test("every task leads to where it is done")
    func deepLinks() {
        let expected: [(String, SetupTaskRoute)] = [
            ("resume", .resumeFlow), ("medication", .medications), ("second-factor", .security),
            ("about-you", .aboutMe), ("reading", .capture), ("source", .integrations),
            ("second-channel", .notifications), ("coach", .assistant),
            ("managed-profile", .web(path: "/settings/access"))
        ]
        for (id, route) in expected {
            #expect(SetupTaskRoute.resolve(taskID: id, resumesNatively: true) == route)
            #expect(row(id, .todo)?.route == route)
        }
        // The flow stands on a screen without a native one: the web flow.
        #expect(SetupTaskRoute.resolve(taskID: "resume", resumesNatively: false) == .web(path: "/onboarding"))
    }

    @Test("a task or a status this build does not know is no row")
    func unknown() {
        #expect(row("new-task", .todo) == nil)
        #expect(row("reading", .unknown) == nil)
        #expect(SetupTaskRoute.resolve(taskID: "new-task", resumesNatively: true) == nil)
    }

    @Test("settled rows fold away; a waiting row and a warning are a status word")
    func cardRows() throws {
        let rows = try rows()
        #expect(SetupCard.visibleRows(rows, showsDone: false).map(\.id) == [
            "resume", "second-factor", "about-you", "reading", "source", "second-channel"
        ])
        #expect(SetupCard.visibleRows(rows, showsDone: true).count == 8)
        let warning = try #require(rows.first { $0.id == "second-factor" })
        #expect(SetupCard.status(for: warning) == HLRowStatus(warning.value, icon: "exclamationmark.triangle.fill", tone: .warning))
        #expect(!SetupCard.showsValueAsText(.warning))
        let open = try #require(rows.first { $0.id == "reading" })
        #expect(SetupCard.status(for: open) == HLRowStatus(open.value))
        let done = try #require(rows.first { $0.id == "medication" })
        #expect(SetupCard.status(for: done) == nil)
        #expect(SetupCard.showsValueAsText(.settled))
        #expect(SetupCard.showsValueAsText(.due))
    }

    @Test("continue setting up opens the flow only where a native screen stands")
    func resumeTarget() {
        let onUnits = SetupFixtures.person(current: "units", segments: SetupFixtures.ownWithCoach)
        #expect(SetupCardHost.resumesNatively(person: onUnits, includesHealthKit: true))
        let onProfile = SetupFixtures.person(
            current: "profile",
            segments: [("you", ["who", "areas", "units"]), ("profile", ["profile"])]
        )
        #expect(SetupCardHost.resumesNatively(person: onProfile, includesHealthKit: true))
        let onUnknown = SetupFixtures.person(current: "consent-2027", segments: [("legal", ["consent-2027"])])
        #expect(!SetupCardHost.resumesNatively(person: onUnknown, includesHealthKit: true))
    }
}

@Suite("Server 1.50: the setup card's state and its hide")
@MainActor
struct SetupStoreTests {
    private func shown(_ shown: Bool) -> SetupState {
        SetupState(person: SetupFixtures.person(
            current: "units",
            segments: SetupFixtures.ownWithCoach,
            cardShown: shown,
            tasks: [SetupState.TaskRow(id: "reading", status: .todo)]
        ))
    }

    @Test("without the key nothing is asked and no card shows")
    func withoutKey() async {
        let spy = SetupTransportSpy(states: [shown(true)])
        let store = SetupStore(transport: spy, isOpen: { false })
        await store.refresh()
        #expect(await store.setCardDismissed(true) == false)
        #expect(await spy.calls.isEmpty)
        #expect(store.card == nil)
        #expect(!store.isAvailable)
    }

    @Test("the card shows when the server says so, and only then")
    func cardFollowsServer() async {
        let visible = SetupStore(transport: SetupTransportSpy(states: [shown(true)]), isOpen: { true })
        await visible.refresh()
        #expect(visible.card?.tasks.map(\.id) == ["reading"])
        let hidden = SetupStore(transport: SetupTransportSpy(states: [shown(false)]), isOpen: { true })
        await hidden.refresh()
        #expect(hidden.card == nil)
    }

    @Test("hide is a write to the server; the card follows its answer")
    func hides() async {
        let spy = SetupTransportSpy(states: [shown(true), shown(false)])
        let store = SetupStore(transport: spy, isOpen: { true })
        await store.refresh()
        #expect(await store.setCardDismissed(true))
        #expect(store.card == nil)
        #expect(store.dismissFailure == nil)
        #expect(await spy.calls == ["GET /api/setup", "PATCH /api/setup cardDismissed=true"])
    }

    @Test("a demo server refuses the hide with 403 setup.demo: the card stays and says why")
    func demo() async {
        let refusal = HLError.server(status: 403, code: "setup.demo", message: "Not available on the demo")
        let store = SetupStore(transport: SetupTransportSpy(states: [shown(true)], failure: refusal), isOpen: { true })
        await store.refresh()
        #expect(await store.setCardDismissed(true) == false)
        #expect(store.dismissFailure == .demo)
        #expect(store.card != nil)
        #expect(!store.isDismissing)
    }

    @Test("any other refusal is a failed hide, never the demo line")
    func otherFailures() {
        #expect(SetupStore.dismissFailure(for: HLError.server(status: 403, code: "auth.scope.insufficient", message: "")) == .failed)
        #expect(SetupStore.dismissFailure(for: HLError.server(status: 500, code: "setup.demo", message: "")) == .failed)
        #expect(SetupStore.dismissFailure(for: HLError.offline) == .failed)
        #expect(SetupStore.dismissFailure(for: HLError.refusedWithReason(code: "setup.demo", reason: "")) == .demo)
    }

    @Test("a hidden card can be shown again from Settings: the hide is lifted on the server")
    func showsAgain() async {
        let hidden = SetupState(person: SetupState.Person(status: .pending, currentStep: "units", cardDismissed: true))
        let spy = SetupTransportSpy(states: [hidden, shown(true)])
        let store = SetupStore(transport: spy, isOpen: { true })
        #expect(!store.canShowCardAgain)
        await store.refresh()
        #expect(store.canShowCardAgain)
        #expect(store.card == nil)
        #expect(await store.setCardDismissed(false))
        #expect(!store.canShowCardAgain)
        #expect(store.card != nil)
        #expect(await spy.calls == ["GET /api/setup", "PATCH /api/setup cardDismissed=false"])
        let closed = SetupStore(transport: SetupTransportSpy(states: [hidden]), isOpen: { false })
        await closed.refresh()
        #expect(!closed.canShowCardAgain)
    }

    @Test("a failed read keeps what was shown; sign-out clears it")
    func readsAndLogout() async {
        let store = SetupStore(transport: SetupTransportSpy(states: [shown(true)]), isOpen: { true })
        await store.refresh()
        #expect(store.card != nil)
        store.clearOnLogout()
        #expect(store.state == nil)
        let failing = SetupStore(transport: SetupTransportSpy(), isOpen: { true })
        await failing.refresh()
        #expect(failing.state == nil)
    }

    @Test("a row that led away makes the next appearance read again, once")
    func rereadsAfterTask() async {
        let spy = SetupTransportSpy(states: [shown(true)])
        let store = SetupStore(transport: spy, isOpen: { true })
        await store.refreshIfTaskWasOpened()
        #expect(await spy.calls.isEmpty)
        store.noteTaskOpened()
        await store.refreshIfTaskWasOpened()
        await store.refreshIfTaskWasOpened()
        #expect(await spy.calls == ["GET /api/setup"])
    }
}
