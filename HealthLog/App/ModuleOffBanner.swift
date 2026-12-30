import SwiftUI

/// **The notice after a link into a switched-off module.**
///
/// A reminder, a widget, a Home Screen quick action or a shortcut can still
/// point at a module the person has since switched off. The router lands
/// such a link on Home (``AppRouter/landOnHome(moduleOff:)``) and this banner
/// says why nothing else opened: the module is off, the server's reason when
/// it sent one, and, for the person's own switch, the way to Settings,
/// Modules. It goes on its own after a few seconds and asks for nothing.
/// Drawn as the start page's one notice (``HomeNoticeCard``).
struct ModuleOffBanner: View {
    let notice: ModuleOffNotice
    /// The server's sentence for this module (``ModuleGate/offReason(_:)``).
    let reason: String?
    let offersModuleSettings: Bool
    let onOpenModules: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HomeNoticeCard(
            ask: Self.ask(notice, reason: reason, offersModuleSettings: offersModuleSettings),
            onAction: offersModuleSettings ? onOpenModules : onDismiss,
            onHide: onDismiss
        )
        .padding(.horizontal, HLLayout.cardInset)
        .padding(.top, HLSpace.sm)
        .frame(maxWidth: HLLayout.readableWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.moduleOffNotice")
        .hlAnnounces(Self.spokenText(notice, reason: reason))
        .task(id: notice.id) {
            try? await Task.sleep(for: ModuleOffNotice.duration)
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }

    /// The two lines of the notice as one sentence each, for VoiceOver.
    static func spokenText(_ notice: ModuleOffNotice, reason: String?) -> String {
        [String(localized: String.LocalizationValue(notice.titleKey)), ModuleOffNotice.detail(reason: reason)]
            .compactMap(\.self)
            .joined(separator: ". ")
    }

    static func ask(_ notice: ModuleOffNotice, reason: String?, offersModuleSettings: Bool) -> DailyAsk {
        .notice(
            "module_off",
            title: String(localized: String.LocalizationValue(notice.titleKey)),
            line: ModuleOffNotice.detail(reason: reason),
            actionKey: offersModuleSettings ? "daily.action.open" : "daily.action.ok"
        )
    }
}

extension AuthenticatedShell {
    /// The banner for `notice`, with the gate's reason and the router's
    /// actions.
    func moduleOffBanner(_ notice: ModuleOffNotice) -> some View {
        let gate = container?.moduleGate
        return ModuleOffBanner(
            notice: notice,
            reason: gate?.offReason(notice.module),
            offersModuleSettings: ModuleOffNotice.offersModuleSettings(state: gate?.reconciledAccessState(notice.module)),
            onOpenModules: { router.openModuleSettings() },
            onDismiss: { router.dismissModuleOffNotice(notice) }
        )
    }
}
