import SwiftUI

/// The address and key of a source without a sign-in, in the order the
/// provider's row names them. For the first connection and for replacing the
/// details later.
///
/// The key stays in this view and goes when it does. The rest is the store's
/// ``ConnectionDraft``, so fetching the key in the browser does not cost it.
/// Both are cleared once the server took them and never shown again.
struct ConnectionDetailsForm: View {
    @Bindable var store: ConnectionStore
    /// The word on the button.
    let saves: LocalizedStringKey
    /// Whether the server took it.
    let onEnd: @MainActor (Bool) -> Void

    @State private var key = ""

    private var provider: ConnectionProvider {
        store.provider
    }

    private var details: ConnectionDetails {
        ConnectionDetails(store.draft, key: key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            ForEach(provider.fields, id: \.self) { field in
                row(field)
            }
            if let page = provider.keyPageURL {
                HLTextLink("connection.keyPage", destination: page)
                    .hlText(.rowSubtitle)
                    .accessibilityIdentifier("connection.keyPage")
            }
            ConnectionGuideLink(provider: provider)
            HLButton(saves, variant: .primary, width: .fitted, isLoading: store.isWorking) {
                Task { await save() }
            }
            .disabled(!details.isComplete(for: provider) || store.isWorking)
            .accessibilityIdentifier("connection.details.save")
        }
        .onDisappear { key = "" }
    }

    @ViewBuilder
    private func row(_ field: ConnectionProvider.Field) -> some View {
        switch field {
        case .address:
            HLFormField("connection.field.address") {
                TextField("connection.field.address", text: $store.draft.address, prompt: Text(verbatim: "https://"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .hlFieldPlate()
                    .accessibilityIdentifier("connection.field.address")
            }
        case let .key(isOptional):
            let label: LocalizedStringKey = isOptional ? "connection.field.keyOptional" : "connection.field.key"
            HLFormField(label) {
                SecureField(label, text: $key, prompt: Text("connection.field.key.prompt"))
                    .hlSecretEntry()
                    .hlFieldPlate()
                    .accessibilityIdentifier("connection.field.key")
            }
        case .validity:
            HLFormPicker(
                "connection.field.validity",
                selection: $store.draft.validityDays,
                options: [nil] + ConnectionDetails.validityChoices.map(Optional.some)
            ) { days in
                days.map { Text(verbatim: Self.validityText(days: $0)) } ?? Text("connection.field.validity.unknown")
            }
            .accessibilityIdentifier("connection.field.validity")
        case .region:
            HLFormPicker(
                "connection.field.region",
                selection: $store.draft.region,
                options: ConnectionDetails.Region.allCases
            ) { region in
                Text(region == .china ? "connection.field.region.china" : "connection.field.region.global")
            }
            .accessibilityIdentifier("connection.field.region")
        }
    }

    /// "90 Tage", worded by the system in the app's language.
    nonisolated static func validityText(days: Int, locale: Locale = AppLanguage.current.formattingLocale) -> String {
        Duration.seconds(days * 86400)
            .formatted(.units(allowed: [.days], width: .wide).locale(locale))
    }

    private func save() async {
        let connected = await store.connect(details)
        if connected { key = "" }
        onEnd(connected)
    }
}

/// The person's own app with a provider: its Client ID and Client Secret,
/// and the one address the provider asks for when the app is registered.
///
/// The secret stays in this view, the Client ID in the store's draft, as in
/// ``ConnectionDetailsForm``.
struct ConnectionAppForm: View {
    @Bindable var store: ConnectionStore
    /// Whether the server took it.
    let onEnd: @MainActor (Bool) -> Void

    @Environment(\.appContainer) private var container
    @State private var clientSecret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            Text("connection.ownApp.intro \(store.provider.displayName)")
                .hlText(.rowSubtitle)
                .fixedSize(horizontal: false, vertical: true)
            if let address = container?.environment.baseURL.flatMap(store.provider.returnAddress(on:)) {
                HLFormField("connection.ownApp.returnAddress") {
                    HLIdentifierText(address.absoluteString)
                        .accessibilityIdentifier("connection.ownApp.returnAddress")
                }
            }
            HLFormField("integration.byo.clientId.placeholder") {
                TextField("integration.byo.clientId.placeholder", text: $store.draft.clientID, prompt: Text(verbatim: ""))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .hlFieldPlate()
                    .accessibilityIdentifier("integration.byo.clientId")
            }
            HLFormField("integration.byo.clientSecret.placeholder") {
                SecureField("integration.byo.clientSecret.placeholder", text: $clientSecret, prompt: Text(verbatim: ""))
                    .hlSecretEntry()
                    .hlFieldPlate()
                    .accessibilityIdentifier("integration.byo.clientSecret")
            }
            ConnectionGuideLink(provider: store.provider)
            // The one primary action while the page asks for the app; beside
            // a sign-in or a connection it is the second.
            HLButton(
                "integration.byo.save",
                variant: store.stage == .needsOwnApp ? .primary : .secondary,
                width: .fitted,
                isLoading: store.isWorking
            ) {
                Task { await save() }
            }
            .disabled(!isComplete || store.isWorking)
            .accessibilityIdentifier("integration.byo.save")
        }
        .onDisappear { clientSecret = "" }
    }

    private var isComplete: Bool {
        !Self.trimmed(store.draft.clientID).isEmpty && !Self.trimmed(clientSecret).isEmpty
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() async {
        let saved = await store.saveCredentials(
            clientId: Self.trimmed(store.draft.clientID),
            clientSecret: Self.trimmed(clientSecret)
        )
        if saved { clientSecret = "" }
        onEnd(saved)
    }
}

/// The setup guide of a provider, in the browser.
struct ConnectionGuideLink: View {
    let provider: ConnectionProvider

    var body: some View {
        if let guide = provider.guideURL {
            HLTextLink("connection.guide", destination: guide)
                .hlText(.rowSubtitle)
                .accessibilityIdentifier("connection.guide")
        }
    }
}

/// The home place Dawarich measures the time away from home against.
struct ConnectionHomeCard: View {
    let store: ConnectionStore
    let places: [ConnectionPlace]

    var body: some View {
        HLCard("connection.home.title", footer: "connection.home.footer") {
            HLFormPicker("connection.home.place", selection: selection, options: options) { label($0) }
                .disabled(store.isWorking)
                .accessibilityIdentifier("connection.home.place")
        }
    }

    private var selection: Binding<Int?> {
        Binding(
            get: { store.chosenHomeID },
            set: { id in
                guard let id, id != store.chosenHomeID else { return }
                Task { await store.saveHome(placeID: id) }
            }
        )
    }

    /// Until a place is chosen here, the first entry says whether one is
    /// chosen at all; the server does not say which.
    private var options: [Int?] {
        let ids = places.map { Optional($0.id) }
        return store.chosenHomeID == nil ? [nil] + ids : ids
    }

    private func label(_ id: Int?) -> Text {
        if let place = places.first(where: { $0.id == id }) { return Text(verbatim: place.name) }
        return Text(store.status?.homePlaceSet == true ? "connection.home.set" : "connection.home.unset")
    }
}
