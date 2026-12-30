import Foundation
import Observation

/// Drives the SpO2 or HRV day curve on its metric page (server 1.51.0,
/// #215). The day navigator works like ``IntradayPulseStore``: `nil`
/// while on today so a page left open over midnight follows the new day,
/// a pinned key after stepping back, never a day after today. All day math
/// uses ``IntradayPulseMath`` in the profile time zone.
///
/// Only what the server answered is shown: a `nil` answer (route gone) or
/// an empty series leaves nothing to draw, and a transport error drops the
/// curve of another day so it never stands under this day's label.
@MainActor
@Observable
final class IntradayVitalStore {
    let kind: IntradayVitalDTO.Kind
    private(set) var day: IntradayVitalDTO?
    private(set) var selectedDateKey: String?
    private(set) var isLoading = false
    private(set) var hasSettledOnce = false
    private(set) var loadFailed = false
    /// The person stepped to another day at least once. Until then an empty
    /// day hides the card (``hidesCard``); afterwards the card and its day
    /// navigator stay, so stepping onto an empty day never loses the way back.
    private(set) var hasStepped = false

    @ObservationIgnored private let repo: IntradayVitalRepository
    /// Counts the reads, so an older answer never lands on a newer day.
    @ObservationIgnored private var generation = 0
    /// The day ``day`` was asked for.
    private var heldDateKey: String?

    init(kind: IntradayVitalDTO.Kind, repo: IntradayVitalRepository) {
        self.kind = kind
        self.repo = repo
    }

    func isOnToday(in zone: TimeZone) -> Bool {
        selectedDateKey == nil || selectedDateKey == IntradayPulseMath.dayKey(in: zone)
    }

    func visibleDateKey(in zone: TimeZone) -> String {
        selectedDateKey ?? IntradayPulseMath.dayKey(in: zone)
    }

    /// The held day, if it is the one the card names. After a step or past
    /// midnight the old curve is still held until the answer is in; it must
    /// not stand under the new day's label meanwhile.
    func dayOnScreen(in zone: TimeZone) -> IntradayVitalDTO? {
        heldDateKey == visibleDateKey(in: zone) ? day : nil
    }

    /// Whether the card stays away: the day it opens on holds no sample at all,
    /// or the server refused the read. The web's rule since 1.51 (HealthLog
    /// c0a77fb1c, `data/shown.ts`): a SpO2 or HRV day with no sample on the day
    /// the card opens on shows no card. A failed load keeps its retry, and a
    /// day with one or two buckets keeps the "not enough readings" line.
    var hidesCard: Bool {
        Self.hidesCard(day: day, hasSettled: hasSettledOnce, loadFailed: loadFailed, hasStepped: hasStepped)
    }

    nonisolated static func hidesCard(
        day: IntradayVitalDTO?,
        hasSettled: Bool,
        loadFailed: Bool,
        hasStepped: Bool
    ) -> Bool {
        guard hasSettled, !loadFailed, !hasStepped else { return false }
        return day?.series.isEmpty ?? true
    }

    /// Reads the visible day, also when one is on screen already: today's
    /// curve grows by the hour, and an empty morning is not empty at noon. How
    /// often a page that comes back asks is the page's matter
    /// (``IntradayDayLoad``). Returns whether an answer arrived.
    @discardableResult
    func load(in zone: TimeZone) async -> Bool {
        await fetch(in: zone)
    }

    func goToPreviousDay(in zone: TimeZone) async {
        guard let previous = IntradayPulseMath.shift(dayKey: visibleDateKey(in: zone), by: -1, in: zone) else { return }
        selectedDateKey = previous
        hasStepped = true
        _ = await fetch(in: zone)
    }

    func goToNextDay(in zone: TimeZone) async {
        let todayKey = IntradayPulseMath.dayKey(in: zone)
        guard let next = IntradayPulseMath.nextDayKey(
            after: visibleDateKey(in: zone),
            todayKey: todayKey,
            in: zone
        ) else { return }
        selectedDateKey = next == todayKey ? nil : next
        hasStepped = true
        _ = await fetch(in: zone)
    }

    /// Reads the visible day and returns whether an answer arrived
    /// (``LoadFreshness``). Only the newest read counts: a read of today that
    /// comes back after a step to another day is dropped. A read cut off
    /// because the page went away changes nothing on the card.
    private func fetch(in zone: TimeZone) async -> Bool {
        generation &+= 1
        let started = generation
        let dateKey = selectedDateKey
        let todayKey = IntradayPulseMath.dayKey(in: zone)
        isLoading = true
        defer { if started == generation { isLoading = false } }
        do {
            let answer = try await repo.fetch(kind: kind, dateKey: dateKey, todayKey: todayKey)
            guard started == generation else { return false }
            day = answer
            heldDateKey = dateKey ?? todayKey
            loadFailed = false
            hasSettledOnce = true
            return true
        } catch {
            guard started == generation, !Task.isCancelled else { return false }
            // The curve of this very day stands through a failed re-read; one
            // of another day must not stay under this day's label.
            if heldDateKey != dateKey ?? todayKey { day = nil }
            loadFailed = true
            hasSettledOnce = true
            return LoadFreshness.arrived(despite: error)
        }
    }
}
