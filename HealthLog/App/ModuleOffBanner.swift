import SwiftUI

/// **The notice after a link into a switched-off module.**
///
/// A reminder, a widget, a Home Screen quick action or a shortcut can still
/// point at a module the person has since switched off. The router lands
/// such a link on Home (``AppRouter/landOnHome(moduleOff:)``) and this banner
/// says why nothing else opened: the module is off, the server's reason when
/// it sent one, and, for the person's own switch, the way to Settings,
/// Modules. It goes on its own after a few seconds and asks for nothing.
struct ModuleOffBanner: View {
    let notice: ModuleOffNotice
    /// The server's sentence for this module (``ModuleGate/offReason(_:)``).
    let reason: String?
    let offersModuleSettings: Bool
    let onOpenModules: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: HLSpace.sm) {
            Image(systemName: "moon.zzz")
                .font(.hlIcon(HLIconSize.rowAction))
                .foregroundStyle(HLText.tertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                Text(LocalizedStringKey(notice.titleKey))
                    .font(.hlHeadline)
                    .foregroundStyle(HLText.primary)
                Text(ModuleOffNotice.detail(reason: reason))
                    .font(.hlSubhead)
                    .foregroundStyle(HLText.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if offersModuleSettings {
                    Button("module.off.notice.openModules", action: onOpenModules)
                        .font(.hlSubhead.weight(.semibold))
                        .buttonStyle(.borderless)
                        .padding(.top, HLSpace.xxs)
                }
            }
            Spacer(minLength: 0)
            Button("Close", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .font(.hlSubhead.weight(.semibold))
                .foregroundStyle(HLText.secondary)
                .buttonStyle(.borderless)
                .frame(minWidth: HLLayout.iconButton, minHeight: HLLayout.iconButton)
        }
        .padding(.leading, HLSpace.md)
        .padding(.vertical, HLSpace.sm)
        .background(
            RoundedRectangle(cornerRadius: HLRadius.md, style: .continuous)
                .fill(HLColor.surfaceElevated)
                .strokeBorder(HLColor.separator, lineWidth: 1)
        )
        .padding(.horizontal, HLLayout.cardInset)
        .padding(.top, HLSpace.sm)
        .frame(maxWidth: HLLayout.readableWidth)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.moduleOffNotice")
        .task(id: notice.id) {
            try? await Task.sleep(for: ModuleOffNotice.duration)
            guard !Task.isCancelled else { return }
            onDismiss()
        }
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
