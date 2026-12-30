import SwiftUI

/// **Canonical unsaved-changes guard for editor sheets.**
///
/// Before this, `interactiveDismissDisabled` was gated only on `isSaving` (or
/// missing entirely on the Labs/Records editors), so a swipe-down on a filled
/// form silently discarded every field. This modifier standardises the fix:
///
///  1. `interactiveDismissDisabled(isDirty || isSaving)` blocks the accidental
///     swipe-to-dismiss the moment the form has unsaved edits (or is mid-save).
///  2. A discard confirmation — presented through the bound `isPresented` flag —
///     gives the operator an explicit "Änderungen verwerfen / Weiter bearbeiten"
///     choice instead of a silent data loss. Since R13-A1 (2026-08-23) it is
///     carried by ``View/hlConfirmDestructive(_:isPresented:message:confirm:confirmIdentifier:cancel:onCancel:action:)``
///     rather than built here, so all 12 call sites inherit the one centred,
///     anchorless shape instead of a second opinion about what a destructive
///     question looks like.
///
/// The sheet's Cancel button routes through ``View/hlDiscardCancel(isDirty:showDiscardConfirm:dismiss:)``
/// (or inlines the same logic): dirty → present the dialog; clean → dismiss
/// immediately. Mirrors the focus + save-outcome conventions already used by
/// `MeasureSheetView`.
struct HLDiscardGuard: ViewModifier {
    /// Whether the form currently holds unsaved edits (compared against its
    /// initial/prefilled state).
    let isDirty: Bool
    /// Whether a save is in flight — kept in the guard so the existing
    /// `isSaving` dismissal-lock is preserved.
    let isSaving: Bool
    /// Drives the discard-confirmation dialog. The Cancel button flips this on
    /// when `isDirty`.
    @Binding var isPresented: Bool
    /// Whether a clean form closes when a link from outside the app arrives.
    /// `false` for a page on a stack: it goes with the stack, and closing
    /// itself would pop the page the link has just opened.
    var closesForLinks = true
    /// Invoked when the operator confirms the discard — the caller dismisses.
    let onDiscard: () -> Void

    /// Optional so previews and tests without a router still render.
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(isDirty || isSaving)
            // A link from outside the app closes a form that holds nothing
            // yet, so its destination is not hidden under the sheet. One with
            // unsaved input stays: the link must not throw away an entry.
            .onChange(of: router?.deepLinkArrivalCount) { _, _ in
                if closesForLinks, Self.closesForDeepLink(isDirty: isDirty, isSaving: isSaving) { dismiss() }
            }
            .hlConfirmDestructive(
                Text("form.discard.confirm.title"),
                isPresented: $isPresented,
                message: Text("form.discard.confirm.message"),
                confirm: Text("form.discard.confirm.discard"),
                cancel: Text("form.discard.confirm.keep"),
                action: onDiscard
            )
    }
}

extension HLDiscardGuard {
    nonisolated static func closesForDeepLink(isDirty: Bool, isSaving: Bool) -> Bool {
        !isDirty && !isSaving
    }
}

extension View {
    /// Applies the canonical unsaved-changes guard (Audit FORM-1). Pair it with a
    /// Cancel button that flips `isPresented` on when `isDirty`, else dismisses.
    ///
    /// - Parameters:
    ///   - isDirty: `true` once the form diverges from its initial state.
    ///   - isSaving: keeps the pre-existing in-flight dismissal-lock.
    ///   - isPresented: binding that drives the discard-confirmation dialog.
    ///   - onDiscard: run when the operator confirms discard (dismiss here).
    func hlDiscardGuard(
        isDirty: Bool,
        isSaving: Bool = false,
        isPresented: Binding<Bool>,
        closesForLinks: Bool = true,
        onDiscard: @escaping () -> Void
    ) -> some View {
        modifier(HLDiscardGuard(
            isDirty: isDirty,
            isSaving: isSaving,
            isPresented: isPresented,
            closesForLinks: closesForLinks,
            onDiscard: onDiscard
        ))
    }
}

/// **An action inside a form that closes the form** ("Pause", "Used up").
///
/// The host closes the sheet once the action is through, past the guard
/// above, and what was typed went with it: a dose changed from 5 to 10 mg was
/// gone after "Pause", without a word. With unsaved input the action waits
/// for the same question a close asks; without, it runs at once.
@MainActor
struct HLClosingAction {
    var isAsking = false
    private var held: (() -> Void)?

    mutating func run(isDirty: Bool, _ action: @escaping () -> Void) {
        guard isDirty else { return action() }
        held = action
        isAsking = true
    }

    /// The person gives up the input: the action runs.
    mutating func proceed() {
        let action = held
        held = nil
        action?()
    }
}

extension View {
    /// Asks before a held ``HLClosingAction`` runs.
    func hlClosingAction(_ closing: Binding<HLClosingAction>) -> some View {
        hlConfirmDestructive(
            Text("form.discard.confirm.title"),
            isPresented: closing.isAsking,
            message: Text("form.discard.confirm.message"),
            confirm: Text("form.discard.confirm.discard"),
            cancel: Text("form.discard.confirm.keep"),
            action: { closing.wrappedValue.proceed() }
        )
    }
}

/// The pages pushed inside one sheet that hold input, or save it, right now.
///
/// The sheet knows its own fields only. A link from outside the app closed a
/// clean medication editor together with the schedule somebody was typing on
/// the page above it.
@MainActor
@Observable
final class HLPushedInput {
    private var holders: Set<UUID> = []

    var isHeld: Bool {
        !holders.isEmpty
    }

    func set(_ id: UUID, holds: Bool) {
        if holds { holders.insert(id) } else { holders.remove(id) }
    }
}

extension EnvironmentValues {
    /// Set by ``HLSheetScaffold`` for the pages of its stack.
    @Entry var hlPushedInput: HLPushedInput?
}

/// Whether the page in a detail column holds changes its save has not kept.
/// A page with ``SwiftUI/View/hlConfirmBar(_:identifier:backIdentifier:isDirty:isBusy:)``
/// reports it on its own; the list beside it asks before another row takes
/// the page's place.
struct HLUnsavedChangesKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}
