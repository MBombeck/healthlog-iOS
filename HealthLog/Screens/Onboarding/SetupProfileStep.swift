import SwiftUI

/// The `profile` screen of "someone I look after" and "both": one sentence
/// and Continue. Continue answers the flow's `confirm` step, so the flow
/// never ends unconfirmed; the managed profile itself is created later on
/// the web (Settings, Access) and stays an open row of the setup card until
/// then.
struct SetupProfileStep: View {
    let isWorking: Bool
    let onContinue: () -> Void

    var body: some View {
        SetupStepScaffold(
            symbol: "person.badge.plus",
            title: "setup.profile.title",
            message: "setup.profile.body",
            isWorking: isWorking,
            onContinue: onContinue,
            content: { EmptyView() }
        )
    }
}
