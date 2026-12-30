import SwiftUI

/// **The history card.**
///
/// New readings always go first; the older history follows on its own in the
/// time left over. This card says how far that has got and offers the one
/// explicit step: "Sync everything now", with the honest note that it wants
/// the phone awake and on the charger.
extension AppleHealthIntegrationDetailScreen {
    var historyCard: some View {
        HistoryCatchUpCard(
            store: HealthHistoryCatchUpStore.shared,
            hasSynced: hkReadiness.displayedLastSyncedAt(serverLastSyncedAt: store.hkConfig?.lastSyncedAt) != nil
        )
    }
}

struct HistoryCatchUpCard: View {
    let store: HealthHistoryCatchUpStore
    /// Before the first sync "0 of 36 complete" reads like a failure; the
    /// card says the count follows the next sync instead.
    let hasSynced: Bool

    var body: some View {
        // No subtitle: "new readings go first, the older history
        // follows on its own" and the four sentences over the button are one
        // short note now, shown only while there is something left to send.
        HLCard("settings.applehealth.history.title") {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                Text(statusText)
                    .font(.hlBody)
                    .foregroundStyle(HLText.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.applehealth.history.status")

                if store.isRunning, let overview = store.overview, overview.totalCount > 0 {
                    ProgressView(value: Double(overview.finishedCount), total: Double(overview.totalCount))
                }

                if hasSynced || store.isRunning, let open = Self.openTypes(store.overview) {
                    Text(open)
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.applehealth.history.open")
                }

                if !(store.overview?.isFinished ?? false) || store.isRunning {
                    Text("settings.applehealth.history.note")
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)

                    HLButton(
                        store.isRunning
                            ? "settings.applehealth.history.stop"
                            : "settings.applehealth.history.sync_all",
                        systemImage: store.isRunning ? "stop.circle" : "arrow.down.circle",
                        variant: .secondary,
                        width: .fitted
                    ) {
                        if store.isRunning {
                            store.stop()
                        } else {
                            store.start()
                        }
                    }
                    .accessibilityIdentifier("settings.applehealth.history.syncAll")
                }
            }
        }
        .task { await store.refresh() }
    }

    static func pauseText(_ reason: HealthUploadPauseReason?) -> String {
        switch reason {
        case .timeout: String(localized: "settings.applehealth.history.stalled.timeout")
        case .busy: String(localized: "settings.applehealth.history.stalled.busy")
        case .offline: String(localized: "settings.applehealth.history.stalled.offline")
        case .rejected: String(localized: "settings.applehealth.history.stalled.rejected")
        case nil: String(localized: "settings.applehealth.history.stalled")
        }
    }

    /// The types whose history is still open, the first few by name; the
    /// diagnostics page has the rest with their dates. `nil` when none is.
    static func openTypes(_ overview: HealthHistoryOverview?) -> String? {
        let open = overview?.types.filter { !$0.isFinished }.map(\.typeIdentifier) ?? []
        var names = HealthAccessTypeNaming.groupedDisplayNames(for: open)
        guard !names.isEmpty else { return nil }
        if names.count > namedTypes + 1 {
            let more = names.count - namedTypes
            names = names.prefix(namedTypes) + [String(localized: "settings.applehealth.history.open.more \(more)")]
        }
        return String(localized: "settings.applehealth.history.open \(names.formatted(.list(type: .and)))")
    }

    private static let namedTypes = 5

    private var statusText: String {
        switch store.phase {
        case .stalled:
            return Self.pauseText(store.pauseReason)
        case .cancelled where !(store.overview?.isFinished ?? false):
            return String(localized: "settings.applehealth.history.cancelled")
        default:
            break
        }
        guard hasSynced || store.isRunning, let overview = store.overview, overview.totalCount > 0 else {
            return String(localized: "settings.applehealth.history.unknown")
        }
        if overview.isFinished {
            return String(localized: "settings.applehealth.history.complete")
        }
        let progress = String(
            localized: "settings.applehealth.history.progress \(overview.finishedCount) \(overview.totalCount)"
        )
        guard store.isRunning else { return progress }
        return progress + "\n" + String(localized: "settings.applehealth.history.running")
    }
}
