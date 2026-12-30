import SwiftUI

/// "Weather" on the environment screen for a person without a movement day
/// (server 1.51, #246): the same day switcher as "Unterwegs" over the
/// same rows. With Dawarich connected ``EnvironmentMovementSection`` shows
/// the weather of its own day and this section stays away.
struct EnvironmentWeatherSection: View {
    let store: DayWeatherStore

    var body: some View {
        if store.phase != .hidden {
            Section {
                switcher
                dayContent
            } header: {
                HLSectionHeader("environment.weather.section")
            }
        }
    }

    private var switcher: some View {
        HLStepperHeader(
            verbatim: store.selectedDay.map(EnvironmentMovementSection.dayTitle) ?? "",
            previousLabel: "environment.movement.previousDay",
            nextLabel: "environment.movement.nextDay",
            canGoPrevious: store.canGoBack,
            canGoNext: store.canGoForward,
            identifier: "environment.weather",
            previous: { Task { await store.step(by: -1) } },
            next: { Task { await store.step(by: 1) } }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("environment.weather.day")
    }

    @ViewBuilder
    private var dayContent: some View {
        switch store.phase {
        case .hidden:
            EmptyView()
        case .loading:
            HLBlockLoading(rows: 2)
        case .failed:
            HLBlockFailure("environment.weather.error", retryIdentifier: "environment.weather.retry") {
                await store.retry()
            }
            .padding(.vertical, HLSpace.xxs)
        case let .loaded(weather):
            if let weather, weather.hasContent {
                EnvironmentWeatherRows(weather: weather)
            } else {
                HLEmptyNote("environment.movement.dayEmpty")
                    .padding(.vertical, HLSpace.xxs)
                    .accessibilityIdentifier("environment.weather.dayEmpty")
            }
        }
    }
}

/// The rows of one day's weather, the same under "Unterwegs" and on its own:
/// values as sent, a `null` left out, the server's flags as plain text.
struct EnvironmentWeatherRows: View {
    let weather: DayWeather

    var body: some View {
        ForEach(EnvironmentMovementSection.weatherRows(weather)) { row in
            HLSettingsStatRow(label: Text(row.label), value: row.value)
                .accessibilityIdentifier("environment.weather.row.\(row.id)")
        }
        let flags = EnvironmentMovementSection.weatherFlags(weather)
        if !flags.isEmpty {
            HLEmptyNote(Text(verbatim: flags.joined(separator: "\n")))
                .accessibilityIdentifier("environment.weather.flags")
        }
    }
}
