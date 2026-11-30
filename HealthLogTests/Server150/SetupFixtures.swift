import Foundation
@testable import HealthLog

/// The setup state as a 1.50 server answers it (`GET /api/setup`, #203),
/// and a transport that records what the app sends.
enum SetupFixtures {
    /// A flow for "me" on a server whose Coach can be served, standing on
    /// the units screen: who and areas are answered.
    static let meOnUnits = """
    {
      "person": {
        "status": "pending",
        "currentStep": "units",
        "segments": [
          {"id": "you", "screens": [
            {"id": "who", "status": "done"}, {"id": "areas", "status": "done"}, {"id": "units", "status": "pending"}]},
          {"id": "sources", "screens": [{"id": "sources", "status": "pending"}]},
          {"id": "reminders", "screens": [{"id": "reminders", "status": "pending"}]},
          {"id": "ai", "screens": [{"id": "ai", "status": "pending"}]}
        ],
        "planned": true,
        "cardShown": true,
        "cardDismissed": false,
        "tasks": [
          {"id": "resume", "status": "todo", "value": null, "deadline": null, "count": null},
          {"id": "medication", "status": "done", "value": null, "deadline": null, "count": null},
          {"id": "second-factor", "status": "warning", "value": null, "deadline": "2026-12-01T00:00:00.000Z", "count": null},
          {"id": "about-you", "status": "todo", "value": null, "deadline": null, "count": null},
          {"id": "reading", "status": "todo", "value": null, "deadline": null, "count": null},
          {"id": "source", "status": "todo", "value": null, "deadline": null, "count": null},
          {"id": "second-channel", "status": "todo", "value": null, "deadline": null, "count": null},
          {"id": "coach", "status": "declined", "value": "off", "deadline": null, "count": null}
        ]
      },
      "instance": null,
      "offers": {"relay": "undecided", "ai": true}
    }
    """

    static func decode(_ json: String) throws -> SetupState {
        try JSONDecoder.hlDefault.decode(SetupState.self, from: Data(json.utf8))
    }

    static func screen(_ id: String, _ status: SetupState.ScreenStatus = .pending) -> SetupState.Screen {
        SetupState.Screen(id: id, status: status)
    }

    /// A person state from segments written as `["you": ["who", "areas"]]`
    /// pairs, in order.
    static func person(
        current: String?,
        segments: [(String, [String])],
        planned: Bool = true,
        status: SetupState.FlowStatus = .pending,
        cardShown: Bool = false,
        tasks: [SetupState.TaskRow] = [],
        firstRunOwed: Bool? = nil
    ) -> SetupState.Person {
        SetupState.Person(
            status: status,
            currentStep: current,
            segments: segments.map { id, screens in
                SetupState.Segment(id: id, screens: screens.map { screen($0) })
            },
            planned: planned,
            cardShown: cardShown,
            tasks: tasks,
            firstRunOwed: firstRunOwed
        )
    }

    /// The plan of an own record with the Coach on offer.
    static let ownWithCoach: [(String, [String])] = [
        ("you", ["who", "areas", "units"]), ("sources", ["sources"]), ("reminders", ["reminders"]), ("ai", ["ai"])
    ]

    /// The plan of an own record on a server without a provider.
    static let ownWithoutCoach: [(String, [String])] = [
        ("you", ["who", "areas", "units"]), ("sources", ["sources"]), ("reminders", ["reminders"])
    ]

    static func ledger(areas: [String] = []) -> SetupLedger {
        SetupLedger(needs: SetupLedger.Needs(areas: areas))
    }
}

/// Records every call and answers from a script.
actor SetupTransportSpy: SetupTransport {
    private(set) var calls: [String] = []
    private var states: [SetupState]
    private var ledgerAnswer: SetupLedger
    private let failure: HLError?
    private let features: [String]?

    init(states: [SetupState] = [], ledger: SetupLedger = SetupLedger(), failure: HLError? = nil, features: [String]? = nil) {
        self.states = states
        ledgerAnswer = ledger
        self.failure = failure
        self.features = features
    }

    func setLedger(_ ledger: SetupLedger) {
        ledgerAnswer = ledger
    }

    /// The scripted states in order; the last one repeats.
    private func nextState() throws -> SetupState {
        guard let first = states.first else { throw HLError.offline }
        if states.count > 1 { states.removeFirst() }
        return first
    }

    func state() async throws -> SetupState {
        calls.append("GET /api/setup")
        return try nextState()
    }

    func setCardDismissed(_ dismissed: Bool) async throws -> SetupState {
        calls.append("PATCH /api/setup cardDismissed=\(dismissed)")
        if let failure { throw failure }
        return try nextState()
    }

    func ledger() async throws -> SetupLedger? {
        calls.append("GET /api/auth/me")
        return ledgerAnswer
    }

    func answer(_ answer: SetupAnswer) async throws -> SetupLedger {
        if let failure { throw failure }
        if case .skipped = answer {
            calls.append("PATCH answers \(answer.step) skipped")
        } else {
            calls.append("PATCH answers \(answer.step)")
        }
        return ledgerAnswer
    }

    func serverFeatures() async -> [String]? {
        features
    }
}
