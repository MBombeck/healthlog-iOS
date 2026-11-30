import Foundation
import Observation

/// **One walk through the setup flow the server resolved** (server 1.50.0,
/// feature key `setup.resolved-state`).
///
/// The server says which screens the flow has and where it stands; this
/// holds the screen on display, sends each answer through `PATCH
/// /api/onboarding/answers` with the step ids the server has published since
/// 1.39, and reads the state again after every write, so "where next" is
/// what the server answered and never what the app thinks it did. Nothing
/// else is written: confirming the flow is the server's own step.
@MainActor
@Observable
final class SetupFlowModel {
    /// The screen on display, `nil` before the walk began and after it ended.
    private(set) var screen: SetupFlowPlan.NativeScreen?
    private(set) var state: SetupState?
    private(set) var ledger = SetupLedger()
    private(set) var isWorking = false
    private(set) var isFinished = false
    /// The last write's failure, until the next attempt.
    private(set) var error: HLError?

    @ObservationIgnored private let transport: SetupTransport
    @ObservationIgnored let includesHealthKit: Bool

    init(transport: SetupTransport, includesHealthKit: Bool) {
        self.transport = transport
        self.includesHealthKit = includesHealthKit
    }

    /// Starts the walk on the resolved state. `false` when no native screen
    /// is left to show, so the caller hands over without a flow.
    @discardableResult
    func begin(state: SetupState, owesDeviceScreens: Bool) async -> Bool {
        self.state = state
        isFinished = false
        error = nil
        screen = SetupFlowPlan.entryScreen(
            person: state.person,
            includesHealthKit: includesHealthKit,
            owesDeviceScreens: owesDeviceScreens
        )
        guard screen != nil else { return false }
        // The answers given so far, for the screens that build on them. A
        // failed read leaves them empty; every screen works without.
        if let read = try? await transport.ledger() { ledger = read }
        return true
    }

    var canGoBack: Bool {
        previousScreen != nil
    }

    func goBack() {
        guard !isWorking, let previous = previousScreen else { return }
        error = nil
        screen = previous
    }

    private var previousScreen: SetupFlowPlan.NativeScreen? {
        guard let screen, let person = state?.person else { return nil }
        return SetupFlowPlan.previousScreen(before: screen, person: person, includesHealthKit: includesHealthKit)
    }

    /// The progress display for the screen on show.
    var progress: [SetupFlowPlan.SegmentProgress] {
        guard let person = state?.person else { return [] }
        return SetupFlowPlan.progress(person: person, current: screen)
    }

    /// Records the answer of the screen on display and moves on.
    func submit(_ answer: SetupAnswer) async {
        guard !isWorking, let current = screen else { return }
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            ledger = try await transport.answer(answer)
            var fresh = try await transport.state()
            // A known question this device cannot ask is passed on the way.
            let passed = SetupFlowPlan.passedScreens(
                after: current, person: fresh.person, includesHealthKit: includesHealthKit
            )
            for step in passed {
                ledger = try await transport.answer(.skipped(step: step))
            }
            if !passed.isEmpty { fresh = try await transport.state() }
            state = fresh
            advance(from: current, person: fresh.person)
        } catch let failure as HLError {
            error = failure
        } catch {
            self.error = .unknown(error.localizedDescription)
        }
    }

    /// The server confirms the flow itself once the last owed step is
    /// answered; the app only moves to the next screen the server lists. A
    /// flow that still owes a screen this build does not have stays open on
    /// the server and shows as "Continue setting up".
    private func advance(from current: SetupFlowPlan.NativeScreen, person: SetupState.Person) {
        if let next = SetupFlowPlan.nextScreen(after: current, person: person, includesHealthKit: includesHealthKit) {
            screen = next
            return
        }
        screen = nil
        isFinished = true
    }
}
