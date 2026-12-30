import SwiftUI

/// **WO-171 — the fixed card the Coach shows instead of an answer when
/// ``CrisisGate`` fired.** No model wrote any of it.
///
/// Calm on purpose, like the PHQ-9 crisis card (``MentalHealthCrisisCard``):
/// an outlined card, never a red alarm. The emergency number is
/// the first button; for suicidality the crisis lines of the region follow,
/// each phone number as its own call button and each website as a link.
/// Showing the card triggers no alert, no notification and no analytics; it
/// only keeps the App Store review prompt away for a week.
struct CoachCrisisCard: View {
    let notice: CrisisGateNotice

    @Environment(\.openURL) private var openURL

    var body: some View {
        HLCard(titleKey, style: .outline) {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                Text(notice.body)
                    .hlText(.prose)
                    .fixedSize(horizontal: false, vertical: true)

                callButton(for: notice.emergencyNumber, variant: .primary)
                    .accessibilityIdentifier("coach.crisis.callEmergency")

                if !notice.crisisResources.isEmpty {
                    Divider()
                    HLCardLabel("mentalHealth.crisis.resourcesTitle")
                    ForEach(notice.crisisResources) { resource in
                        resourceRow(resource)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("coach.crisis.card")
        .onAppear { ReviewPromptCoordinator.live.noteHardMoment() }
    }

    private var titleKey: LocalizedStringKey {
        switch notice.kind {
        case .emergency: "coach.crisis.emergency.title"
        case .suicidality: "coach.crisis.suicidality.title"
        }
    }

    /// "Call 112" as a full-width button that dials.
    @ViewBuilder
    private func callButton(for number: String, variant: HLButton.Variant) -> some View {
        if let url = CrisisGateNotice.telURL(number) {
            HLButton(
                Text(String(format: String(localized: "coach.crisis.call"), number)),
                systemImage: "phone.fill",
                variant: variant
            ) {
                openURL(url)
            }
        }
    }

    private func resourceRow(_ resource: CrisisResource) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            if let name = MentalHealthCrisisCard.name(for: resource.id) {
                Text(name)
                    .hlText(.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(resource.contacts.enumerated()), id: \.offset) { _, contact in
                contactView(contact)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A phone number becomes a call button, a domain a link, anything else
    /// ("Text HOME to 741741") plain text, the same shapes the PHQ-9 card
    /// recognises.
    @ViewBuilder
    private func contactView(_ contact: String) -> some View {
        if let url = MentalHealthCrisisCard.link(for: contact) {
            if url.scheme == "tel" {
                callButton(for: contact, variant: .secondary)
            } else {
                HLTextLink(verbatim: contact, destination: url)
            }
        } else {
            Text(contact)
                .hlText(.note)
        }
    }
}

/// **WO-171 — Apple's on-device guardrail stopped the answer.** Replaces the
/// bare "Response failed. Please try again." with what the person can do: ask
/// their doctor, call the emergency number in an emergency, and, when an
/// external provider is set up and consented to, ask it instead.
struct CoachGuardrailNotice: View {
    let emergencyNumber: String
    let canAskExternal: Bool
    let onAskExternal: () -> Void

    var body: some View {
        HLCard(style: .outline) {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                Text(String(format: String(localized: "coach.crisis.guardrail.body"), emergencyNumber))
                    .hlText(.prose)
                    .fixedSize(horizontal: false, vertical: true)
                if canAskExternal {
                    HLButton("coach.guardrail.askExternal", systemImage: "cloud", variant: .secondary, action: onAskExternal)
                        .accessibilityIdentifier("coach.guardrail.askExternal")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("coach.guardrail.notice")
    }
}
