import SwiftUI

/// **The setup flow as the server resolved it** (server 1.50.0, feature key
/// `setup.resolved-state`): the segments as the progress display, one native
/// screen per screen id the app knows, each answer written before the next
/// screen shows. Used after sign-in and from "Continue setting up" on the
/// setup card.
struct SetupFlowView: View {
    let model: SetupFlowModel
    /// The flow reached its end (or has no further screen on this device).
    let onFinished: () -> Void
    /// `nil` where the flow cannot be left (first run after sign-in).
    var onClose: (() -> Void)?

    @Environment(\.appContainer) private var container

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.canGoBack {
                    HLIconButton(systemImage: "chevron.left", label: "onboarding.back") { model.goBack() }
                        .accessibilityIdentifier("setup.flow.back")
                }
                Spacer(minLength: 0)
                if let onClose {
                    // Closes the setup sheet, not a card.
                    // swiftlint:disable:next hl_no_raw_dismiss
                    HLIconButton(systemImage: "xmark", label: "setup.flow.later", action: onClose)
                        .accessibilityIdentifier("setup.flow.close")
                }
            }
            .frame(minHeight: HLLayout.rowMinHeight)
            .padding(.horizontal, HLLayout.pageMargin)
            // Head, segments and the step below share the onboarding column.
            .hlOnboardingColumn()

            if let screen = model.screen, let person = model.state?.person {
                SetupSegmentBar(
                    segments: model.progress,
                    position: SetupFlowPlan.position(person: person, current: screen).position
                )
                .padding(.horizontal, HLLayout.pageMargin)
                .hlOnboardingColumn()
            }

            if model.error != nil {
                // The answer did not arrive: the screen stays and says so.
                Text("setup.flow.failed")
                    .hlText(.note, status: HLColor.statusBad)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, HLLayout.pageMargin)
                    .padding(.top, HLLayout.rowGap)
                    .hlOnboardingColumn()
                    .accessibilityIdentifier("setup.flow.failed")
            }

            Group {
                if let screen = model.screen {
                    step(screen)
                } else {
                    HLInlineProgress()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(HLColor.background.ignoresSafeArea())
        .accessibilityIdentifier("setup.flow")
        .onChange(of: model.isFinished) { _, finished in
            if finished { onFinished() }
        }
    }

    @ViewBuilder
    private func step(_ screen: SetupFlowPlan.NativeScreen) -> some View {
        switch screen {
        case .who:
            SetupWhoStep(answered: model.ledger.needs.recordTarget, isWorking: model.isWorking) { target in
                submit(.who(recordTarget: target))
            }
        case .areas:
            SetupAreasStep(
                answered: model.ledger.needs.areas,
                isWorking: model.isWorking,
                onContinue: { submit(.areas($0)) },
                onSkip: { submit(.skipped(step: screen.rawValue)) }
            )
        case .units:
            SetupUnitsStep(
                needs: model.ledger.needs,
                displayName: container?.settingsStore.profile?.displayName ?? "",
                isWorking: model.isWorking,
                onContinue: { answer in Task { await submitUnits(answer) } },
                onSkip: { submit(.skipped(step: screen.rawValue)) }
            )
        case .profile:
            SetupProfileStep(isWorking: model.isWorking) { submit(.confirm(managedRecordId: nil)) }
        case .sources:
            // Apple Health is this device's own data source: no pairing
            // code, the system sheet is the whole connection.
            HealthKitPermissionStep(
                onNext: { submit(.sources(["apple-health"])) },
                onSkip: { submit(.skipped(step: screen.rawValue)) }
            )
        case .reminders:
            NotificationsPermissionStep(
                onNext: { submit(.reminders) },
                onSkip: { submit(.skipped(step: screen.rawValue)) }
            )
        case .ai:
            // Shown only when the server lists the screen, which it does
            // only while a provider can serve the Coach.
            AISourceStep(
                onNext: { submit(.ai) },
                onSkip: { submit(.skipped(step: screen.rawValue)) }
            )
        }
    }

    private func submit(_ answer: SetupAnswer) {
        Task { await model.submit(answer) }
    }

    /// The name goes through the profile route, the rest through the answers
    /// route, which writes the same account columns Settings does.
    private func submitUnits(_ answer: SetupUnitsStep.Answer) async {
        if let store = container?.settingsStore,
           !answer.displayName.isEmpty,
           answer.displayName != (store.profile?.displayName ?? "")
        {
            var patch = ProfilePatch()
            patch.displayName = .some(answer.displayName)
            _ = await store.updateProfile(patch)
        }
        await model.submit(.units(
            unitPreference: answer.unitPreference.rawValue,
            glucoseUnit: answer.glucoseUnit?.serverValue,
            timezone: answer.timezone
        ))
    }
}
