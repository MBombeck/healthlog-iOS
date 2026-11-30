import Foundation

// **The Live Activity question (device finding 25.11.).** The consent to Live
// Activity starts over the relay sat behind a switch in Settings that only
// showed while the server offered `start`. Whoever turned the relay on before
// that never met it. The app now asks once, in context, as soon as everything
// else is in place; a wish stored by an earlier "Turn on" is still granted
// without a second question.

/// "Not now" to the Live Activity question, per account on this device.
struct RelayLiveActivityDecline: Codable, Equatable {
    /// The medications with a Live Activity when the person answered.
    var medicationIds: [String]
    /// Nothing asks again: the one second asking is spent, or the person
    /// switched it off in Settings.
    var isFinal: Bool
}

/// When the question is due. Pure, so every condition is testable.
enum RelayLiveActivityQuestionGate {
    struct State: Equatable {
        /// The relay is on and the server offers `start` (features key and
        /// `push.relay.liveActivity`).
        var available = false
        /// The server holds this device's binding.
        var bound = false
        /// The consent is given already.
        var consented = false
        /// An earlier "Turn on" asked for it; it is granted without asking.
        var wished = false
        /// iOS allows Live Activities for the app.
        var activitiesAllowed = false
        /// The medications whose Live Activity is on.
        var medicationIds: Set<String> = []
        var decline: RelayLiveActivityDecline?
    }

    static func asks(_ state: State) -> Bool {
        guard state.available, state.bound, !state.consented, !state.wished,
              state.activitiesAllowed, !state.medicationIds.isEmpty else { return false }
        guard let decline = state.decline else { return true }
        // A "Not now" holds. One more asking, and only for a medication
        // whose Live Activity was switched on since.
        return !decline.isFinal && !state.medicationIds.isSubset(of: decline.medicationIds)
    }
}

extension PushRelayStore {
    var liveActivityDecline: RelayLiveActivityDecline? {
        get {
            defaults.data(forKey: key("liveActivityDeclined"))
                .flatMap { try? JSONDecoder().decode(RelayLiveActivityDecline.self, from: $0) }
        }
        set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key("liveActivityDeclined"))
        }
    }

    func liveActivityQuestionState(medicationIds: Set<String>, activitiesAllowed: Bool) -> RelayLiveActivityQuestionGate.State {
        .init(
            available: liveActivityUpdatesAvailable,
            bound: capability.device?.relayState == .bound,
            consented: liveActivityUpdatesOn,
            wished: defaults.bool(forKey: key("liveActivityWanted")),
            activitiesAllowed: activitiesAllowed,
            medicationIds: medicationIds,
            decline: liveActivityDecline
        )
    }

    /// The shell asks the Live Activity question now.
    func asksLiveActivityQuestion(medicationIds: Set<String>, activitiesAllowed: Bool) -> Bool {
        RelayLiveActivityQuestionGate.asks(liveActivityQuestionState(medicationIds: medicationIds, activitiesAllowed: activitiesAllowed))
    }

    /// "Not now". The first one remembers which medications had a Live
    /// Activity; the answer to the second asking is final.
    func answerLiveActivityNotNow(medicationIds: Set<String>) {
        liveActivityDecline = RelayLiveActivityDecline(medicationIds: medicationIds.sorted(), isFinal: liveActivityDecline != nil)
    }

    /// The switch in Settings went off: the person decided, nothing asks.
    func closeLiveActivityQuestion() {
        liveActivityDecline = RelayLiveActivityDecline(medicationIds: liveActivityDecline?.medicationIds ?? [], isFinal: true)
    }

    /// "Allow": the same consent as the switch. The registration with the
    /// consent and the push-to-start token goes out at once.
    func allowLiveActivityFromQuestion() async {
        await setLiveActivityUpdates(true)
    }
}
