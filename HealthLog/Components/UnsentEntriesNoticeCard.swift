import SwiftUI

/// **Entries that were not saved** (#390): the start page's one notice
/// (``HomeNoticeCard``) says how many there are and opens their page. It stays
/// while there is one; what becomes of each is decided there.
struct UnsentEntriesNoticeCard: View {
    @Environment(SyncStateStore.self) private var syncState
    @Environment(AppRouter.self) private var router

    var body: some View {
        if !syncState.unsentEntries.isEmpty {
            HomeNoticeCard(ask: Self.ask(count: syncState.unsentEntries.count), onAction: router.requestUnsentEntries)
        }
    }

    static func ask(count: Int) -> DailyAsk {
        .notice(
            "unsent_entries",
            title: String(localized: "med.action_not_saved.title"),
            line: String(localized: "sync.activity.attention.failedWrites \(count)"),
            actionKey: "daily.action.open",
            stays: true
        )
    }
}
