import SwiftUI

/// The one question under the first PHQ-9 or GAD-7 result: may this and later
/// results go to Apple Health. Built like the Health Records offer in Labs:
/// title, one sentence why, one button, the cross declines.
struct AssessmentHealthOfferCard: View {
    let export: AssessmentHealthExport

    var body: some View {
        HLCard(
            "mentalHealth.appleHealth.offer.title",
            subtitle: "mentalHealth.appleHealth.offer.subtitle",
            trailing: {
                HLDismissButton(label: "labs.healthRecords.decline") { export.decline() }
                    .accessibilityIdentifier("mentalHealth.appleHealth.decline")
            },
            content: {
                HLButton(
                    "mentalHealth.appleHealth.offer.allow",
                    systemImage: "heart.text.square",
                    variant: .secondary,
                    isLoading: export.isRequesting
                ) {
                    Task { await export.allow() }
                }
                .accessibilityIdentifier("mentalHealth.appleHealth.allow")
            }
        )
        .accessibilityIdentifier("mentalHealth.appleHealth.offer")
    }
}

/// The switch among the special syncs of the Apple Health page.
struct AssessmentHealthToggleRow: View {
    let export: AssessmentHealthExport

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            HLSettingsToggleRow(
                title: "settings.applehealth.assessments.label",
                description: "settings.applehealth.assessments.footer",
                isOn: Binding(
                    get: { export.isEnabled },
                    set: { newValue in Task { await export.setEnabled(newValue) } }
                ),
                isBusy: export.isRequesting,
                isEnabled: !export.isRequesting,
                accessibilityID: "HealthAccess.assessmentsToggle"
            )
            if export.wasRefused, !export.isEnabled {
                Text("settings.applehealth.assessments.refused")
                    .hlText(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("HealthAccess.assessmentsRefused")
            }
        }
        .onAppear { export.reloadChoice() }
    }
}
