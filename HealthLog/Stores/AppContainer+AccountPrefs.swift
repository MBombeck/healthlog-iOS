import Foundation

extension AppContainer {
    /// **The account's zone and glucose unit, out of the app process.**
    ///
    /// The widget extension (and an intent the system runs there) cannot read the
    /// app's `UserDefaults.standard`; the paired watch cannot read anything on the
    /// phone. Both need the ACCOUNT's glucose unit to take a reading in, and the
    /// extension needs the account zone to name "today" (``ProfileDay``).
    ///
    /// - The zone already flows through ``ProfileTimeZoneBox/shared``, which
    ///   mirrors every push into ``SharedAccountPrefs``. This copies an existing
    ///   install's app-scoped mirror across once (the update path).
    /// - The glucose unit follows `SettingsStore.onGlucoseUnitChange` into the
    ///   same App-Group mirror and re-pushes the watch snapshot, and the value
    ///   the store holds right now is copied across at wiring time.
    /// - #365: a weight, blood-pressure or unit-system change re-pushes the
    ///   watch snapshot too, because the wrist enters in those units.
    ///
    /// Both writes are scoped to the signed-in account and no-op without one;
    /// the logout cascade clears the mirror (`performFullLocalLogout`).
    static func wireSharedAccountPrefs(
        settingsStore: SettingsStore,
        profileTimeZoneBox: ProfileTimeZoneBox,
        sharedPrefs: SharedAccountPrefs = .live,
        onUnitsChange: @escaping @MainActor () -> Void
    ) {
        settingsStore.onGlucoseUnitChange = { unit in
            sharedPrefs.setGlucoseUnit(unit)
            onUnitsChange()
        }
        sharedPrefs.setGlucoseUnit(settingsStore.glucoseUnit)
        // Unit system + weight unit, for Siri weight/temperature.
        settingsStore.onAccountUnitsChange = { units in
            sharedPrefs.setAccountUnits(system: units.system, weight: units.weight)
            onUnitsChange()
        }
        sharedPrefs.setAccountUnits(system: settingsStore.unitPreference, weight: settingsStore.weightUnit)
        profileTimeZoneBox.mirrorIntoSharedIfUnset()
    }
}

extension AppContainer {
    /// Logout: the watch snapshot (Privacy H4) and the App-Group account prefs
    /// (#115 B5 — zone and glucose unit, which the extension reads) belong to
    /// the account that is leaving. Runs after the store registry, whose
    /// settings reset still writes the prefs once more.
    /// A review prompt still waiting ends; that it was asked, and on how many
    /// days the app was used, belongs to the installation and stays.
    func resetDeviceMirrorsOnLogout() {
        resetWatchSnapshotOnLogout()
        SharedAccountPrefs.live.clear()
        ReviewPromptCoordinator.live.resetForSignOut()
        Self.removeAccountFiles()
    }

    /// Every App-Group file that says something about the account that leaves.
    /// The next account on the device must start without any of them.
    nonisolated static func removeAccountFiles(containerURL: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: WidgetAppGroup.identifier))
    {
        guard let containerURL else { return }
        for file in AppGroupFile.allCases where file.ending == .removedAtSignOut {
            try? FileManager.default.removeItem(at: containerURL.appendingPathComponent(file.name, isDirectory: false))
        }
    }
}

/// The files the app shares with its widgets, its notification extension and
/// its Live Activities, and what becomes of each when an account signs out.
///
/// The list of what to delete used to be kept by hand, and the mood tapped in
/// the widget was not on it: the next person on the phone saw it. A new file is
/// a new case, and a case has to answer ``ending``. `AppGroupFileTests` finds
/// a file name that is not here.
enum AppGroupFile: CaseIterable {
    case externalTakeLog, resolvedDoses, resolvedDosesListInstant
    case widgetDoseOutcome, widgetPendingConfirm, widgetMoodOutcome
    case liveActivityLabel, liveActivityLabels
    case deliveredReminders, deliveryCounters, openedPushes
    case captureRequest
    case widgetSnapshot
    case pushReplayGuard

    enum Ending {
        /// About the account: gone with it.
        case removedAtSignOut
        /// Its writer puts an empty one in its place, so the widgets have
        /// something to read (`WidgetSnapshotWriter.reset()`).
        case replacedByItsWriter
        /// About the phone. Removed, a push already opened could be opened again.
        case kept
    }

    var name: String {
        switch self {
        case .externalTakeLog: WidgetAppGroup.externalTakeLogFilename
        case .resolvedDoses: ResolvedDoseLedger.filename
        case .resolvedDosesListInstant: ResolvedDoseLedger.listInstantFilename
        case .widgetDoseOutcome: WidgetAppGroup.doseOutcomeFilename
        case .widgetPendingConfirm: WidgetAppGroup.pendingConfirmFilename
        case .widgetMoodOutcome: WidgetMoodOutcomeStore.filename
        case .liveActivityLabel: RelayLiveActivityLabel.filename
        case .liveActivityLabels: RelayActivityLabels.filename
        case .deliveredReminders: RelayDeliveredReminders.filename
        case .deliveryCounters: PushDeliveryCounters.filename
        case .openedPushes: RelayOpenedLedger.filename
        case .captureRequest: WidgetAppGroup.captureRequestFilename
        case .widgetSnapshot: WidgetAppGroup.snapshotFilename
        case .pushReplayGuard: RelayFileReplayStore.filename
        }
    }

    var ending: Ending {
        switch self {
        case .externalTakeLog, .resolvedDoses, .resolvedDosesListInstant, .widgetDoseOutcome, .widgetPendingConfirm,
             .widgetMoodOutcome, .liveActivityLabel, .liveActivityLabels, .deliveredReminders, .deliveryCounters,
             .openedPushes, .captureRequest:
            .removedAtSignOut
        case .widgetSnapshot:
            .replacedByItsWriter
        case .pushReplayGuard:
            .kept
        }
    }
}
