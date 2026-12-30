import Foundation
import Observation

/// The state behind ``EnvironmentWeatherSection``: the stored weather of one
/// day for a person without a movement day on screen (server 1.51, #246).
///
/// With Dawarich connected the weather stands under "Unterwegs" and follows
/// that section's day (``MovementStore/weather``). Without it that section
/// never picks a day, so the weather the server sends in the same
/// `GET /api/day/{date}` was never read. This store reads it from the last
/// day the overview reports and steps one day back or forward.
///
/// The block has no feature key; the read goes out only to a server from
/// 1.51 on, so an older one sees no extra request. A last day without a
/// block (a delegate, no stored row) shows no section.
@MainActor
@Observable
final class DayWeatherStore {
    enum Phase: Equatable {
        /// Nothing to show: not asked, an older server, or no block.
        case hidden
        case loading
        /// The day's block; `nil` when nothing is stored for this day.
        case loaded(DayWeather?)
        case failed
    }

    /// The first server that sends the block.
    nonisolated static let minimumServerVersion = "1.51.0"

    private(set) var phase: Phase = .hidden
    private(set) var selectedDay: String?

    @ObservationIgnored private var memo: [String: DayWeather?] = [:]
    @ObservationIgnored private let fetch: @Sendable (String) async throws -> DayWeather?
    @ObservationIgnored private let isServed: () -> Bool
    @ObservationIgnored private let today: () -> String

    init(
        fetch: @escaping @Sendable (String) async throws -> DayWeather?,
        isServed: @escaping () -> Bool = { KnownServerVersion.isAtLeast(DayWeatherStore.minimumServerVersion) },
        today: @escaping () -> String = { MovementDay.today() }
    ) {
        self.fetch = fetch
        self.isServed = isServed
        self.today = today
    }

    convenience init(repository: MovementRepository) {
        self.init(fetch: { day in try await repository.weather(on: day) })
    }

    // MARK: - Switcher bounds

    /// Always open: the server names how many days it holds, not the first
    /// one, and the stored days have gaps (a trip before the home was set, a
    /// chosen backfill range). A bound guessed from the count would lock real
    /// days away; a day without a row says so instead.
    var canGoBack: Bool {
        guard let day = selectedDay else { return false }
        return MovementDay.shift(day, by: -1) != nil
    }

    var canGoForward: Bool {
        guard let day = selectedDay, let next = MovementDay.shift(day, by: 1) else { return false }
        return next <= today()
    }

    // MARK: - Loading

    /// Reads or drops the weather after a movement read. A movement day shows
    /// its own weather; without one the weather gets its own section. After a
    /// failed movement read nobody knows which of the two it is, so nothing
    /// is added.
    func follow(_ movement: MovementStore.Phase, context: EnvironmentContextSummaryDTO) async {
        switch movement {
        case .hidden, .notConnected, .noData:
            await load(context: context)
        case .loading, .failed, .ready:
            hide()
        }
    }

    /// Reads the selected day again, or the overview's last stored day on the
    /// first read. A refresh that fails keeps what is on screen.
    func load(context: EnvironmentContextSummaryDTO) async {
        guard isServed(), context.days > 0, let latest = context.latestDate else {
            hide()
            return
        }
        let isFirst = selectedDay == nil
        let day = selectedDay ?? min(latest, today())
        guard isFirst else { return await read(day) }
        do {
            guard let weather = try await fetch(day), weather.hasContent else { return hide() }
            memo[day] = weather
            selectedDay = day
            phase = .loaded(weather)
        } catch {
            // The section opens with a day it can show; until then it is away.
            hide()
        }
    }

    /// Steps by one day (`-1` back, `+1` forward) within bounds.
    func step(by offset: Int) async {
        guard offset < 0 ? canGoBack : canGoForward,
              let day = selectedDay,
              let next = MovementDay.shift(day, by: offset < 0 ? -1 : 1) else { return }
        selectedDay = next
        await read(next)
    }

    func retry() async {
        guard let day = selectedDay else { return }
        await read(day)
    }

    /// Drops the section, for a movement day that carries the weather itself.
    func hide() {
        phase = .hidden
        selectedDay = nil
    }

    private func read(_ day: String) async {
        if let cached = memo[day] {
            phase = .loaded(cached)
        } else {
            phase = .loading
        }
        do {
            let weather = try await fetch(day)
            memo[day] = .some(weather)
            guard selectedDay == day else { return }
            phase = .loaded(weather)
        } catch {
            if MovementStore.isCancellation(error) || Task.isCancelled { return }
            guard selectedDay == day, memo[day] == nil else { return }
            phase = .failed
        }
    }
}
