import SwiftUI

/// **Build 6.2 — medication lifecycle (pause / reactivate / end).**
///
/// Split out of `EditMedicationSheet.swift` so that file stays under SwiftLint's
/// `file_length` + `type_body_length` budgets (pure code movement, no behaviour
/// change). The `@State` / `@Environment` members it drives are non-private on
/// the host struct for this extension's reach.
extension EditMedicationSheet {
    /// Pause / reactivate / end-course controls + the server `pausedAt` state.
    /// Pause and reactivate flip `active` (the server stamps / clears
    /// `pausedAt`); "Behandlung beenden" ends the course now on a server that
    /// offers it (`canEndCourse`), else sets `endsOn` to today, without
    /// archiving the row in either case. Each action dismisses on success via
    /// `onSaved` (the list re-reads the canonical row).
    ///
    /// An ended course (#230) shows no "paused since" and offers no pause
    /// or resume; with nothing left to offer the section stays away
    /// (``showsLifecycleSection``).
    @ViewBuilder
    var lifecycleSection: some View {
        let actions = MedicationLifecycleAction.offered(for: medication)
        if showsLifecycleSection {
            Section {
                if !medication.active, !medication.courseHasEnded, let pausedAt = medication.pausedAt {
                    LabeledContent {
                        Text(pausedAt, style: .relative)
                            .foregroundStyle(HLText.secondary)
                    } label: {
                        HLRowTitle("med.lifecycle.paused.label")
                    }
                }
                // The same actions, by the same rule, as the menu in the bar of
                // the medication page (``MedicationLifecycleAction``). End and
                // Start follow `canEndCourse` / `canStartCourse`; an older server
                // offers End as before and no Start.
                ForEach(actions) { action in
                    HLSettingsActionRow(icon: action.icon, title: action.title, presents: .confirm) {
                        if action.asksFirst {
                            showEndConfirm = true
                        } else {
                            // The sheet closes behind it: unsaved input asks first.
                            closing.run(isDirty: isDirty) {
                                Task { await runLifecycle { await action.run(on: store, medicationID: medication.id) } }
                            }
                        }
                    }
                }
                if let lifecycleError {
                    HLFormErrorText(lifecycleError.userFacingDescription)
                        .font(.hlSubhead)
                }
            } header: {
                HLSectionHeader("med.lifecycle.section")
            } footer: {
                // One consequence the buttons do not show: a pause does not
                // count as missed. "Beenden" states its own in the confirmation;
                // "Reaktivieren" needs no sentence.
                if actions.contains(.pause) {
                    Text("med.lifecycle.footer.active")
                        .font(.hlCaption)
                }
            }
            .hlFormRowSurface()
            .disabled(isProcessingLifecycle || isSaving)
            .hlClosingAction($closing)
            .hlConfirmDestructive(
                MedicationEndQuestion(medication: medication).title,
                isPresented: $showEndConfirm,
                message: MedicationEndQuestion(medication: medication).message(discardingInput: isDirty),
                confirm: MedicationEndQuestion(medication: medication).confirm,
                cancel: MedicationEndQuestion(medication: medication).cancel,
                action: {
                    Task { await runLifecycle { await MedicationLifecycleAction.end.run(on: store, medicationID: medication.id) } }
                }
            )
        }
    }

    /// Whether the section has anything to show: an action, or the error of
    /// the last one.
    var showsLifecycleSection: Bool {
        !MedicationLifecycleAction.offered(for: medication).isEmpty || lifecycleError != nil
    }

    /// Runs a lifecycle mutation, then dismisses on success/queued or surfaces
    /// the error inline (mirrors `save()`'s outcome handling + haptics).
    func runLifecycle(_ action: () async -> MedicationsStore.WriteOutcome) async {
        guard !isProcessingLifecycle else { return }
        isProcessingLifecycle = true
        defer { isProcessingLifecycle = false }
        lifecycleError = nil
        let outcome = await action()
        switch outcome {
        case .success, .queued:
            saveTick &+= 1
            onSaved()
        case let .failed(err):
            lifecycleError = err
            saveErrorTick &+= 1
        }
    }
}
