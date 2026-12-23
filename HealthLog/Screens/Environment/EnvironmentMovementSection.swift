import SwiftUI

/// "Unterwegs" on the environment screen: one day of
/// movement from Dawarich, as `GET /api/day/{date}` reports it in its
/// `movement` block (server v1.43).
///
/// A plain day switcher (back, forward, never into the future) over the
/// rows the server filled: distance in total, by car and by train in the
/// server's unit, places visited, time away from home and a travel day with
/// its country. A `null` is never shown as zero; its row is left out. No new
/// navigation: the section lives in the screen's own list.
struct EnvironmentMovementSection: View {
    let store: MovementStore

    var body: some View {
        switch store.phase {
        case .hidden:
            EmptyView()
        case .loading:
            Section {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("environment.movement.loading")
            } header: {
                header
            }
        case .notConnected:
            Section {
                note("environment.movement.notConnected")
                    .accessibilityIdentifier("environment.movement.notConnected")
            } header: {
                header
            }
        case .noData:
            Section {
                note("environment.movement.noData")
                    .accessibilityIdentifier("environment.movement.noData")
            } header: {
                header
            }
        case .failed:
            Section {
                failedRow
            } header: {
                header
            }
        case .ready:
            Section {
                switcher
                dayContent
            } header: {
                header
            }
            weatherSection
        }
    }

    /// The selected day's stored weather below "Unterwegs" (server 1.51,
    /// #246), as the web's day view shows it: values as sent, a `null`
    /// left out, the server's flags as plain text. No block, no section.
    @ViewBuilder
    private var weatherSection: some View {
        if let weather = store.weather, weather.hasContent {
            Section {
                ForEach(Self.weatherRows(weather)) { row in
                    HLSettingsStatRow(label: Text(row.label), value: row.value)
                        .accessibilityIdentifier("environment.weather.row.\(row.id)")
                }
                let flags = Self.weatherFlags(weather)
                if !flags.isEmpty {
                    HLEmptyNote(Text(verbatim: flags.joined(separator: "\n")))
                        .accessibilityIdentifier("environment.weather.flags")
                }
            } header: {
                HLSectionHeader("environment.weather.section")
            }
        }
    }

    private var header: some View {
        HLSectionHeader("environment.movement.section")
    }

    // MARK: - Switcher

    /// ‹ day › through the shared stepper, like the sleep night and the day
    /// pulse; a side that would leave the stored range or reach past today
    /// is dimmed and off.
    private var switcher: some View {
        HLStepperHeader(
            verbatim: store.selectedDay.map(Self.dayTitle) ?? "",
            previousLabel: "environment.movement.previousDay",
            nextLabel: "environment.movement.nextDay",
            canGoPrevious: store.canGoBack,
            canGoNext: store.canGoForward,
            identifier: "environment.movement",
            previous: { Task { await store.step(by: -1) } },
            next: { Task { await store.step(by: 1) } }
        )
        // A container of its own carries the day's identifier, so the
        // chevrons keep theirs (`environment.movement.previous`, `.next`).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("environment.movement.day")
    }

    // MARK: - Day

    @ViewBuilder
    private var dayContent: some View {
        switch store.dayPhase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, alignment: .center)
        case .failed:
            failedRow
        case let .loaded(movement):
            if let movement, movement.hasValues {
                ForEach(Self.rows(movement)) { row in
                    HLSettingsStatRow(label: Text(row.label), value: row.value)
                        .accessibilityIdentifier("environment.movement.row.\(row.id)")
                }
            } else {
                note("environment.movement.dayEmpty")
                    .accessibilityIdentifier("environment.movement.dayEmpty")
            }
        }
    }

    private var failedRow: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            Text("environment.movement.error")
                .font(.hlSubhead)
                .foregroundStyle(HLText.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HLButton(HLControlWord.retry.key, variant: .secondary) {
                Task { await store.retry() }
            }
            .accessibilityIdentifier("environment.movement.retry")
        }
        .padding(.vertical, HLSpace.xxs)
        .accessibilityIdentifier("environment.movement.failed")
    }

    private func note(_ key: LocalizedStringKey) -> some View {
        HLEmptyNote(key)
            .padding(.vertical, HLSpace.xxs)
    }
}

// MARK: - Wording (pure, testable)

extension EnvironmentMovementSection {
    /// One shown row: what it is, and the server's value as text.
    struct Row: Identifiable, Equatable {
        let id: String
        let label: LocalizedStringResource
        let value: String
    }

    /// The rows of one day, in a fixed order; every `nil` is left out.
    nonisolated static func rows(_ movement: DayMovement, locale: Locale = AppLanguage.current.formattingLocale) -> [Row] {
        var rows: [Row] = []
        if let distance = movement.distance {
            let legs: [Row?] = [
                distance.total.map { Row(
                    id: "total",
                    label: "environment.movement.distance.total",
                    value: Self.distance($0, unit: distance.unit, locale: locale)
                ) },
                distance.driving.map { Row(
                    id: "driving",
                    label: "environment.movement.distance.driving",
                    value: Self.distance($0, unit: distance.unit, locale: locale)
                ) },
                distance.train.map { Row(
                    id: "train",
                    label: "environment.movement.distance.train",
                    value: Self.distance($0, unit: distance.unit, locale: locale)
                ) }
            ]
            rows += legs.compactMap(\.self)
        }
        if let places = movement.placesVisited {
            rows.append(Row(id: "places", label: "environment.movement.places", value: places.formatted(.number.locale(locale))))
        }
        if let minutes = movement.awayFromHomeMinutes {
            rows.append(Row(id: "away", label: "environment.movement.away", value: Self.duration(minutes: minutes, locale: locale)))
        }
        if let travel = movement.travel, travel.isTravelDay {
            rows.append(Row(id: "travel", label: "environment.movement.travelDay", value: Self.country(travel.countryCode, locale: locale)))
        }
        return rows
    }

    /// The weather rows of one day, in the web's order; every `nil` is left out.
    nonisolated static func weatherRows(
        _ weather: DayWeather,
        locale: Locale = AppLanguage.current.formattingLocale
    ) -> [Row] {
        let degrees = weather.temperatureUnit == "fahrenheit" ? "°F" : "°C"
        let rainUnit = weather.precipitationUnit == "in" ? "in" : "mm"
        let figure = { (value: Double, digits: Int, unit: String) in
            HLNumberFormat.decimal(value, fractionDigits: digits, locale: locale) + "\u{00A0}" + unit
        }
        var rows: [Row] = []
        if let low = weather.low {
            rows.append(Row(id: "low", label: "environment.weather.low", value: figure(low, 1, degrees)))
        }
        if let high = weather.high {
            rows.append(Row(id: "high", label: "environment.weather.high", value: figure(high, 1, degrees)))
        }
        if let rain = weather.precipitation {
            rows.append(Row(
                id: "precip",
                label: "environment.weather.precipitation",
                value: figure(rain, rainUnit == "in" ? 2 : 1, rainUnit)
            ))
        }
        if let swing = weather.pressureSwingHpa {
            rows.append(Row(id: "pressure", label: "environment.weather.pressureSwing", value: figure(swing, 1, "hPa")))
        }
        return rows
    }

    /// The server's flags as plain lines, in the web's order. A pollen kind
    /// this build does not name is shown as sent.
    nonisolated static func weatherFlags(_ weather: DayWeather) -> [String] {
        var lines: [String] = []
        if weather.flags.hotNight { lines.append(String(localized: "environment.weather.flag.hotNight")) }
        if !weather.flags.highPollen.isEmpty {
            let kinds = weather.flags.highPollen.map(pollenName).joined(separator: ", ")
            lines.append(String(localized: "environment.weather.flag.highPollen \(kinds)"))
        }
        if weather.flags.veryPoorAir { lines.append(String(localized: "environment.weather.flag.veryPoorAir")) }
        return lines
    }

    nonisolated static func pollenName(_ kind: String) -> String {
        switch kind {
        case "alder": String(localized: "environment.weather.pollen.alder")
        case "birch": String(localized: "environment.weather.pollen.birch")
        case "grass": String(localized: "environment.weather.pollen.grass")
        case "mugwort": String(localized: "environment.weather.pollen.mugwort")
        case "olive": String(localized: "environment.weather.pollen.olive")
        case "ragweed": String(localized: "environment.weather.pollen.ragweed")
        default: kind
        }
    }

    /// The server's figure to one decimal, as it was rounded, with its unit.
    nonisolated static func distance(_ value: Double, unit: String, locale: Locale) -> String {
        HLNumberFormat.decimal(value, fractionDigits: 1, locale: locale) + "\u{00A0}" + unit
    }

    /// Minutes as hours and minutes in the interface language ("3 Std., 20 Min.").
    nonisolated static func duration(minutes: Int, locale: Locale) -> String {
        Duration.seconds(max(minutes, 0) * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }

    /// The country's name in the interface language, the code itself when
    /// the name is unknown, and "yes" when the server names no country.
    nonisolated static func country(_ code: String?, locale: Locale) -> String {
        guard let code, !code.isEmpty else {
            return String(localized: "environment.movement.travelDay.yes")
        }
        return locale.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
    }

    /// The switcher's title: weekday and date of the server's day key.
    nonisolated static func dayTitle(_ key: String) -> String {
        dayTitle(key, locale: AppLanguage.current.formattingLocale)
    }

    nonisolated static func dayTitle(_ key: String, locale: Locale) -> String {
        guard let date = MovementDay.date(key) else { return key }
        var style = Date.FormatStyle(date: .complete, time: .omitted).locale(locale)
        style.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return date.formatted(style)
    }
}
