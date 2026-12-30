import SwiftUI

/// **The facts behind the emergency card (#280).**
///
/// Directly above ``EmergencyWalletCard`` in About me, built like the body
/// data card: read-only rows, then the row that opens the edit sheet. A text
/// the server cannot read says so and is never shown as missing. Medical ID
/// in the Health app is Apple's own and no app can write it, so the footer
/// says it is separate and a row opens the Health app.
struct EmergencyProfileCard: View {
    /// The record on screen; another one starts over with its own store.
    let recordID: String?

    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL
    @State private var store: EmergencyProfileStore?
    @State private var showEdit = false

    var body: some View {
        content
            .task(id: recordID) {
                guard let container else { return }
                let wallet = container.emergencyWalletStore
                let created = EmergencyProfileStore(repository: EmergencyProfileRepository(api: container.api)) {
                    // The card in Wallet is made of these facts. The sheet
                    // does not wait for the pass.
                    Task { await wallet.refresh() }
                }
                await created.load()
                guard !Task.isCancelled else { return }
                store = created
            }
            .onChange(of: recordID) { store = nil }
            .sheet(isPresented: $showEdit) {
                if let store, let profile = store.profile {
                    EmergencyProfileSheet(store: store, profile: profile)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch store?.state {
        case nil, .loading, .unavailable:
            // A real (zero-height) view: a `.task` on `EmptyView` never runs.
            Color.clear
                .frame(height: 0)
                .accessibilityHidden(true)
        case .failed:
            HLCard("emergencyProfile.title") {
                HLBlockFailure("emergencyProfile.loadFailed", retryIdentifier: "aboutMe.emergencyProfile.retry") {
                    await store?.load()
                }
            }
        case let .loaded(profile):
            card(profile)
        }
    }

    private func card(_ profile: EmergencyProfile) -> some View {
        HLCard("emergencyProfile.title", footer: "emergencyProfile.medicalID.footer", layout: .rows) {
            ForEach(EmergencyProfileCopy.rows(profile)) { row in
                HLSettingsStatRow(
                    label: Text(LocalizedStringKey(row.label)),
                    value: row.value ?? String(localized: "emergencyProfile.value.none"),
                    tint: row.value == nil ? HLText.tertiary : HLText.secondary,
                    wrapsLabel: true
                )
                .accessibilityIdentifier("aboutMe.\(row.label)")
            }
            HLSettingsActionRow(icon: "square.and.pencil", title: "emergencyProfile.edit", presents: .sheet) {
                // Needs a real server: in the demo, a short notice.
                guard !DemoNotice.intercept() else { return }
                showEdit = true
            }
            .accessibilityIdentifier("aboutMe.emergencyProfile.edit")
            HLSettingsActionRow(icon: "heart.text.square", title: "Open Apple Health", presents: .external) {
                if let url = HKReadinessStore.healthAppDeepLink { openURL(url) }
            }
            .accessibilityIdentifier("aboutMe.emergencyProfile.medicalID")
        }
        .accessibilityIdentifier("aboutMe.emergencyProfile")
    }
}

/// Wording of the profile, pure so the rules are tested without a view.
enum EmergencyProfileCopy {
    struct Row: Identifiable, Equatable {
        /// The label's catalogue key.
        let label: String
        /// `nil` for a fact nobody recorded.
        let value: String?

        var id: String {
            label
        }
    }

    static func rows(_ profile: EmergencyProfile) -> [Row] {
        [
            Row(label: "emergencyProfile.bloodType", value: profile.bloodType.map(label)),
            Row(label: "emergencyProfile.organDonor", value: profile.organDonor.map(label)),
            Row(label: "emergencyProfile.advanceDirective", value: profile.advanceDirective.map(label)),
            Row(label: "emergencyProfile.contacts", value: text(profile.contacts)),
            Row(label: "emergencyProfile.implants", value: text(profile.implants)),
            Row(label: "emergencyProfile.note", value: text(profile.note))
        ]
    }

    static func text(_ text: EmergencyText) -> String? {
        switch text {
        case .empty: nil
        case .unreadable: String(localized: "anamnesis.state.unreadable")
        case let .text(value): value
        }
    }

    static func label(_ value: EmergencyBloodType) -> String {
        switch value {
        case .aPositive: String(localized: "emergencyProfile.bloodType.A_POS")
        case .aNegative: String(localized: "emergencyProfile.bloodType.A_NEG")
        case .bPositive: String(localized: "emergencyProfile.bloodType.B_POS")
        case .bNegative: String(localized: "emergencyProfile.bloodType.B_NEG")
        case .abPositive: String(localized: "emergencyProfile.bloodType.AB_POS")
        case .abNegative: String(localized: "emergencyProfile.bloodType.AB_NEG")
        case .oPositive: String(localized: "emergencyProfile.bloodType.O_POS")
        case .oNegative: String(localized: "emergencyProfile.bloodType.O_NEG")
        case .unknown: String(localized: "Unknown")
        case .unrecognized: String(localized: "anamnesis.state.unreadable")
        }
    }

    static func label(_ value: OrganDonorStatus) -> String {
        switch value {
        case .yes: String(localized: "life.yes")
        case .no: String(localized: "life.no")
        case .unknown: String(localized: "life.noAnswer")
        case .unrecognized: String(localized: "anamnesis.state.unreadable")
        }
    }

    static func label(_ value: AdvanceDirectiveStatus) -> String {
        switch value {
        case .exists: String(localized: "emergencyProfile.advanceDirective.EXISTS")
        case .noDirective: String(localized: "emergencyProfile.advanceDirective.NONE")
        case .unknown: String(localized: "life.noAnswer")
        case .unrecognized: String(localized: "anamnesis.state.unreadable")
        }
    }

    /// The picker's values: the known ones, and the stored one when this
    /// build does not know it, so opening the sheet never drops it.
    static func choices<Value: Equatable>(_ known: [Value], stored: Value?) -> [Value] {
        guard let stored, !known.contains(stored) else { return known }
        return known + [stored]
    }
}
