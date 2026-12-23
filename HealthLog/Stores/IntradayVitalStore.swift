import Foundation
import Observation

/// Drives the SpO2 or HRV day curve on its metric page (server 1.51.0,
/// #215). The day navigator works like ``IntradayPulseStore``: `nil`
/// while on today so a page left open over midnight follows the new day,
/// a pinned key after stepping back, never a day after today. All day math
/// uses ``IntradayPulseMath`` in the profile time zone.
///
/// Only what the server answered is shown: a `nil` answer (route gone) or
/// an empty series leaves nothing to draw, a transport error drops the
/// previous day so its curve never stands under another day's label.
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

    func load(in zone: TimeZone) async {
        if hasSettledOnce { return }
        await fetch(in: zone)
    }

    func refresh(in zone: TimeZone) async {
        await fetch(in: zone)
    }

    func goToPreviousDay(in zone: TimeZone) async {
        guard let previous = IntradayPulseMath.shift(dayKey: visibleDateKey(in: zone), by: -1, in: zone) else { return }
        selectedDateKey = previous
        hasStepped = true
        await fetch(in: zone)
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
        await fetch(in: zone)
    }

    private func fetch(in zone: TimeZone) async {
        let todayKey = IntradayPulseMath.dayKey(in: zone)
        isLoading = true
        defer {
            isLoading = false
            hasSettledOnce = true
        }
        do {
            day = try await repo.fetch(kind: kind, dateKey: selectedDateKey, todayKey: todayKey)
            loadFailed = false
        } catch {
            day = nil
            loadFailed = true
        }
    }
}
