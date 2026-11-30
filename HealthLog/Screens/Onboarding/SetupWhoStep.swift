import SwiftUI

/// The first screen of the setup flow: whose record this is. Nothing is
/// chosen up front; the answer pins the flow's segments on the server.
struct SetupWhoStep: View {
    /// The server's record targets, in its order.
    static let targets = ["me", "someone-else", "both"]

    let answered: String?
    let isWorking: Bool
    let onContinue: (String) -> Void

    @State private var selection: String?

    var body: some View {
        SetupStepScaffold(
            symbol: "person.2",
            title: "setup.who.title",
            message: "setup.who.body",
            isWorking: isWorking,
            canContinue: selection != nil,
            onContinue: { if let selection { onContinue(selection) } },
            content: {
                HLCard(layout: .rows) {
                    ForEach(Self.targets, id: \.self) { target in
                        HLChoiceRow(
                            Self.title(for: target),
                            detail: Self.hint(for: target),
                            isSelected: selection == target,
                            mode: .singleOpen
                        ) { selection = target }
                            .accessibilityIdentifier("setup.who.\(target)")
                    }
                }
            }
        )
        .onAppear { if selection == nil { selection = answered } }
    }

    static func title(for target: String) -> LocalizedStringKey {
        switch target {
        case "someone-else": "setup.who.someoneElse"
        case "both": "setup.who.both"
        default: "setup.who.me"
        }
    }

    static func hint(for target: String) -> LocalizedStringKey? {
        switch target {
        case "someone-else": "setup.who.someoneElse.hint"
        case "both": "setup.who.both.hint"
        default: nil
        }
    }
}
