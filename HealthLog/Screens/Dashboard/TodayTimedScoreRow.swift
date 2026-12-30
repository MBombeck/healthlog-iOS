import SwiftUI

/// The score row in the order of the day (#361, ``TodayTimeOfDay``).
///
/// The order is taken when the page is opened and kept until the next
/// opening: a return from another tab, a pushed page or the background
/// (``TodayTimeOfDay/Opening``). A glance at the app switcher or the
/// notifications is none.
struct TodayTimedScoreRow: View {
    let tiles: [TodayScoreTile]
    let onOpen: (TodayScoreTile) -> Void

    @Environment(DailyDigestStore.self) private var store
    @Environment(DashboardLayoutStore.self) private var layoutStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var opening = TodayTimeOfDay.Opening()

    var body: some View {
        TodayScoreRow(tiles: shownTiles, onOpen: onOpen)
            .onAppear { opening.drawn(lead: lead) }
            .onDisappear { opening.left() }
            .onChange(of: scenePhase) { old, _ in
                // With yesterday's scores nothing is decided: the first read
                // of the new day takes this row down and starts over.
                guard old == .background, store.isReadToday else { return }
                opening.returned(lead: lead)
            }
    }

    /// The first body runs before `onAppear`: it draws what `onAppear` keeps.
    private var shownTiles: [TodayScoreTile] {
        var opening = opening
        opening.drawn(lead: lead)
        return opening.order(tiles, follows: follows, ring: \.id.ring)
    }

    private var follows: Bool {
        guard Self.isOn else { return false }
        return TodayTimeOfDay.ringsFollow(
            isRowChoosable: ServerFeatureKeys.isOpen(.dashboardHeroRings),
            chosen: store.morning?.heroRings?.chosenRings,
            layout: layoutStore.layout
        )
    }

    /// ``TodayTimeOfDay/isOn``; the picture of the morning shows it regardless.
    private static var isOn: Bool {
        #if DEBUG
            if HermeticUITestSupport.isMorning == true { return true }
        #endif
        return TodayTimeOfDay.isOn
    }

    /// What leads if the page is opened now.
    private var lead: [HeroRingID] {
        guard follows else { return [] }
        return TodayTimeOfDay.lead(
            isMorning: Self.isMorning,
            fromToday: Set(tiles.filter { !$0.isStale }.map(\.id.ring))
        )
    }

    private static var isMorning: Bool {
        #if DEBUG
            if let fixed = HermeticUITestSupport.isMorning { return fixed }
        #endif
        return TodayTimeOfDay.isMorning(at: .now)
    }
}
