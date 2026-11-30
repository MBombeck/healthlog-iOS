#if DEBUG
    import SwiftUI

    /// **The setup flow and the setup card on their own, for pictures.**
    ///
    /// Stands in for the root when the app launches with ``launchArgument``:
    /// the flow resumed on "Region and units" of a server-resolved state, or
    /// with ``cardArgument`` the "Finish setting up" card with one row of
    /// every state. Everything is invented and nothing is asked of a server.
    struct SetupShotsHost: View {
        static let launchArgument = "-uitest-setup150"
        static let cardArgument = "-uitest-setup150-card"
        /// The flow on the profile screen of "someone I look after".
        static let profileArgument = "-uitest-setup150-profile"
        /// The row of Settings, Account that shows the card again.
        static let settingsArgument = "-uitest-setup150-settings"

        @State private var model = SetupFlowModel(transport: SetupShotsTransport(), includesHealthKit: true)

        var body: some View {
            if ProcessInfo.processInfo.arguments.contains(Self.cardArgument) {
                HLPage {
                    SetupCard(
                        rows: SetupTaskPresentation.rows(for: Self.state.person.tasks, resumesNatively: true),
                        onOpen: { _ in },
                        onHide: {}
                    )
                }
                .background(HLColor.background.ignoresSafeArea())
            } else if ProcessInfo.processInfo.arguments.contains(Self.settingsArgument) {
                HLPage {
                    HLCard(layout: .rows) {
                        SetupCardShowAgainRow {}
                    }
                }
                .background(HLColor.background.ignoresSafeArea())
            } else {
                let profile = ProcessInfo.processInfo.arguments.contains(Self.profileArgument)
                SetupFlowView(model: model, onFinished: {})
                    .task { await model.begin(state: profile ? Self.managedState : Self.state, owesDeviceScreens: false) }
            }
        }

        /// "Someone I look after": the flow stands on its last screen.
        nonisolated static let managedState = SetupState(person: SetupState.Person(
            status: .pending,
            currentStep: "profile",
            segments: [
                SetupState.Segment(id: "you", screens: ["who", "areas", "units"].map { SetupState.Screen(id: $0, status: .done) }),
                SetupState.Segment(id: "profile", screens: [SetupState.Screen(id: "profile", status: .pending)])
            ],
            planned: true
        ))

        /// A flow for "me" with the Coach on offer, standing on the units
        /// screen, and the card's rows in every state.
        nonisolated static let state: SetupState = {
            let json = """
            {"person":{"status":"pending","currentStep":"units","segments":[
              {"id":"you","screens":[{"id":"who","status":"done"},{"id":"areas","status":"done"},{"id":"units","status":"pending"}]},
              {"id":"sources","screens":[{"id":"sources","status":"pending"}]},
              {"id":"reminders","screens":[{"id":"reminders","status":"pending"}]},
              {"id":"ai","screens":[{"id":"ai","status":"pending"}]}],
              "planned":true,"cardShown":true,"cardDismissed":false,"tasks":[
              {"id":"resume","status":"todo","value":null,"deadline":null,"count":null},
              {"id":"medication","status":"done","value":null,"deadline":null,"count":null},
              {"id":"second-factor","status":"warning","value":null,"deadline":"2026-12-03T00:00:00.000Z","count":null},
              {"id":"about-you","status":"todo","value":null,"deadline":null,"count":null},
              {"id":"reading","status":"done","value":null,"deadline":null,"count":null},
              {"id":"source","status":"todo","value":null,"deadline":null,"count":null},
              {"id":"second-channel","status":"todo","value":null,"deadline":null,"count":null},
              {"id":"coach","status":"todo","value":"add-key","deadline":null,"count":null}]},
             "instance":null,"offers":{"relay":"undecided","ai":true}}
            """
            let decoded = try? JSONDecoder.hlDefault.decode(SetupState.self, from: Data(json.utf8))
            return decoded ?? SetupState(person: SetupState.Person(status: .done, currentStep: nil))
        }()
    }

    /// Answers the invented state and keeps every write to itself.
    private struct SetupShotsTransport: SetupTransport {
        private var ledgerAnswer: SetupLedger {
            SetupLedger(needs: SetupLedger.Needs(recordTarget: "me", areas: ["blood-pressure", "glucose", "sleep"]))
        }

        func state() async throws -> SetupState {
            SetupShotsHost.state
        }

        func setCardDismissed(_: Bool) async throws -> SetupState {
            SetupShotsHost.state
        }

        func ledger() async throws -> SetupLedger? {
            ledgerAnswer
        }

        func answer(_: SetupAnswer) async throws -> SetupLedger {
            ledgerAnswer
        }

        func serverFeatures() async -> [String]? {
            [SetupFeature.key]
        }
    }
#endif
