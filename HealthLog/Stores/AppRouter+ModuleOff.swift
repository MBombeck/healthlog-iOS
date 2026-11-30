import Foundation

/// **Links into a switched-off module.**
///
/// The web answers such a link with a notice in place of the page
/// (`ModulePageGate`), naming the reason and offering Settings, Modules for
/// the person's own switch. The app has no page to stand in for: the Meds tab
/// is not built while its module is off, and the mood sheet would record into
/// a module the person switched off. So the link lands on Home, and Home
/// shows the same notice as a calm banner (``ModuleOffBanner``). Nothing is
/// recorded and no screen of the module opens.
extension AppRouter {
    /// Whether `key` is off for the account. `false` until the gate is wired.
    func isOff(_ key: ModuleKey) -> Bool {
        isModuleEnabled?(key) == false
    }

    /// Whether the medications module is off, by the gate or by the layout
    /// the shell reported (the tab bar it built without the Meds tab).
    var isMedicationsOff: Bool {
        isOff(.medications) || !shellLayout.medicationsTab
    }

    /// Home at its root, with the notice for `module`.
    func landOnHome(moduleOff module: ModuleKey) {
        selectedTab = .home
        homePath = .init()
        moduleOffNotice = ModuleOffNotice(module: module, sequence: (moduleOffNotice?.sequence ?? 0) &+ 1)
    }

    /// The banner was closed or ran out.
    func dismissModuleOffNotice(_ notice: ModuleOffNotice) {
        guard moduleOffNotice == notice else { return }
        moduleOffNotice = nil
    }

    /// The notice's "Settings, Modules": the switchboard, back stack More,
    /// Settings, Modules.
    func openModuleSettings() {
        moduleOffNotice = nil
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(SettingsRoute.modules)
    }
}

/// One link that led into a switched-off module. `sequence` makes a second
/// link a second notice.
struct ModuleOffNotice: Equatable, Sendable, Identifiable {
    let module: ModuleKey
    let sequence: Int

    var id: Int {
        sequence
    }

    /// How long the banner stays when nobody touches it.
    nonisolated static let duration: Duration = .seconds(8)

    /// The catalog key of the banner's title, one sentence per module so each
    /// language can say it in its own grammar. Modules without a sentence of
    /// their own share the generic one.
    nonisolated var titleKey: String {
        switch module {
        case .medications: "module.off.notice.medications.title"
        case .mood: "module.off.notice.mood.title"
        case .glucose: "module.off.notice.glucose.title"
        default: "module.off.notice.generic.title"
        }
    }

    /// The line under the title: the server's reason when it sent one,
    /// otherwise where the switch is.
    nonisolated static func detail(reason: String?) -> String {
        reason ?? String(localized: "module.off.notice.body")
    }

    /// The action is offered only for the person's own switch, as on the
    /// web: an operator's or a grant owner's switch is not theirs to change.
    nonisolated static func offersModuleSettings(state: ModuleAccessState?) -> Bool {
        state?.offersSwitch ?? true
    }
}
