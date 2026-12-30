import SwiftUI

/// **"Disconnect" on an integration page: it asks first.**
///
/// The one button every integration page uses to end a connection
/// (Withings, WHOOP, Nightscout and the server-OAuth providers). The UI audit
/// of build 328 found all of them disconnecting on the first tap (B3). A
/// disconnect stops every future sync and, for an OAuth provider, costs a
/// full sign-in to undo, so it goes through the delete ladder like every
/// other red action that ends something (``HLDeleteButton`` with a confirmed
/// ``HLDeleteAction``): the shared centred question, a Cancel that is always
/// there, and no second run while the first is on its way.
///
/// Question and message are the web's ("Disconnect Oura?", "Future syncs
/// stop. Readings already imported stay in your history."), with the
/// provider's name put in, so no page words its own.
struct IntegrationDisconnectButton: View {
    static let defaultIdentifier = "integration.disconnect.button"

    /// The provider as the page names it ("Withings", "WHOOP"). A brand name,
    /// never translated.
    let providerName: String
    var identifier: String = IntegrationDisconnectButton.defaultIdentifier
    let disconnect: @MainActor () async -> Void

    var body: some View {
        HLDeleteButton(
            "Disconnect",
            form: .page,
            width: .fitted,
            action: Self.action(providerName: providerName, perform: disconnect)
        )
        .accessibilityIdentifier(identifier)
    }

    /// The confirmed step behind the button: the web's question with the
    /// provider's name, and "Disconnect" as the red answer.
    static func action(
        providerName: String,
        perform: @escaping @MainActor () async -> Void
    ) -> HLDeleteAction {
        .confirmed(
            verbatim: String(localized: "integration.disconnect.confirm.title \(providerName)"),
            message: String(localized: "integration.disconnect.confirm.message"),
            word: "integration.disconnect.confirm.action",
            symbol: "xmark.circle",
            perform: perform
        )
    }
}
