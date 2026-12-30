import Foundation
#if canImport(WidgetKit)
    import WidgetKit
#endif

// MARK: - Surfaces outside SwiftUI that follow the module map

extension AppContainer {
    /// Connects the module map to everything that cannot read ``ModuleGate``
    /// while it draws: the router (links into a switched-off module), the App
    /// Group mirror the widgets, controls and App Intents read, the App
    /// Shortcuts the system offers, and the local medication reminders.
    func wireModuleSurfaces() {
        // A link is followed before `/api/auth/me` has answered (a tap that
        // started the app), so until then the last known map decides, as it
        // does for the requests (``wireModuleDisabledMirror(apiClient:gate:)``).
        appRouter.isModuleEnabled = { [weak moduleGate] key in
            ModuleSurfaceChange.isEnabled(key, loaded: moduleGate?.modules, lastKnown: Self.launchModuleMap())
        }
        let mirror = ModuleStateMirror()
        let medicationsStore = medicationsStore
        moduleGate.observeModules { [weak medicationsStore] old, new in
            mirror.write(modules: new)
            Self.reloadModuleBoundExtensions()
            // A switched-off medications module plans no reminder and no Live
            // Activity; on again, the same pass plans them anew. The
            // reconcile reads the gate itself (``wireReminderPlanning()``).
            if ModuleSurfaceChange.medicationsFlipped(from: old, to: new) {
                medicationsStore?.reconcileSpeziSchedulerIfAvailable()
            }
        }
    }

    /// Widgets and controls draw from the App Group; a changed map changes
    /// what they draw. The App Shortcuts re-read their parameters.
    static func reloadModuleBoundExtensions() {
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            if #available(iOS 18.0, *) {
                ControlCenter.shared.reloadAllControls()
            }
        #endif
        HealthLogAppShortcuts.updateAppShortcutParameters()
    }
}

/// Which change of the map concerns which surface, decided without the
/// container so the rule is testable.
enum ModuleSurfaceChange {
    /// Whether a surface of `key` may be opened: by the loaded map, before
    /// the first load by the last known one, without either yes.
    nonisolated static func isEnabled(
        _ key: ModuleKey,
        loaded: [String: Bool]?,
        lastKnown: @autoclosure () -> [String: Bool]?
    ) -> Bool {
        ModuleGate.isEnabled(key, in: loaded ?? lastKnown())
    }

    /// Whether the medications module went on or off between two maps.
    nonisolated static func medicationsFlipped(from old: [String: Bool]?, to new: [String: Bool]?) -> Bool {
        ModuleGate.isEnabled(.medications, in: old) != ModuleGate.isEnabled(.medications, in: new)
    }
}
