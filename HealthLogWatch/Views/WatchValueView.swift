import SwiftUI

/// The value behind "My value" (#369): name, number, when it was taken and
/// its days, and the way into the entry where the wrist can record it. Opened
/// by the widget only; the watch app has no list of values.
struct WatchValueView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchNavigator.self) private var navigator
    let choice: String

    private var state: WatchSnapshot.ValueState {
        client.snapshot.value(for: choice)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle { title.privacySensitive(WidgetValueChoice.isNamePrivate(choice)) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !client.hasReceived {
            WatchMessageState(title: "Syncing…", systemImage: "arrow.triangle.2.circlepath")
        } else if !client.signedIn {
            WatchMessageState(title: "Sign in on your iPhone", systemImage: "iphone")
        } else {
            ScrollView {
                VStack(spacing: HLSpace.sm) {
                    switch state {
                    case let .reading(reading): value(reading)
                    case .missing: message("widget.value.none")
                    case .switchedOff: message("widget.value.off")
                    }
                    logButton
                }
                .padding(.vertical, HLSpace.sm)
            }
        }
    }

    private func value(_ reading: WatchReading) -> some View {
        VStack(spacing: HLSpace.sm) {
            VStack(spacing: HLSpace.xxs) {
                valueText(reading.latest)
                    .font(.hlLargeTitle)
                    .foregroundStyle(LAColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                    .privacySensitive()
                if !reading.latest.unit.isEmpty {
                    Text(verbatim: reading.latest.unit)
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.textSecondary)
                        .privacySensitive(WidgetValueChoice.isNamePrivate(choice))
                }
                Text(verbatim: WatchValueDate.text(reading.latest.recordedAt, at: Date()))
                    .font(.hlCaption)
                    .foregroundStyle(LAColor.textSecondary)
            }
            .accessibilityElement(children: .combine)
            if reading.trend.count >= 2 {
                WidgetTrendLine(points: reading.trend.map { (at: $0.at, value: $0.value) }, surface: .watchLatestMeasurement)
                    .frame(height: WidgetMetrics.minTapTarget)
                    .accessibilityHidden(true)
            }
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.hlHeadline)
            .foregroundStyle(LAColor.textSecondary)
            .multilineTextAlignment(.center)
    }

    /// Only where the wrist has an entry for it.
    @ViewBuilder
    private var logButton: some View {
        if state != .switchedOff, let entry {
            Button {
                navigator.open(entry)
            } label: {
                Label("Log", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(LAColor.text)
            .padding(.top, HLSpace.xs)
            .accessibilityIdentifier("watch.value.log")
        }
    }

    /// The entry of this value, `nil` for one the wrist cannot record. The last
    /// reading of all leads to the list of kinds.
    private var entry: WatchRoute? {
        let route = WatchRoute.value(choice == WidgetValueChoice.latest ? nil : choice, tap: .log)
        if case .value = route { return nil }
        return route
    }

    /// The name the widget has, also without a value (``WatchSnapshot/valueName(of:)``).
    private var title: Text {
        if case let .reading(reading) = state, !reading.latest.title.isEmpty { return Text(verbatim: reading.latest.title) }
        if let known = client.snapshot.valueName(of: choice) { return Text(verbatim: known.title) }
        if choice == WidgetValueChoice.mood { return Text("Mood") }
        if WidgetValueChoice.isNamePrivate(choice) { return Text("widget.value.own_name") }
        return switch WatchMeasurementKind(rawValue: choice) {
        case .bloodPressure: Text("Blood pressure")
        case .weight: Text("Weight")
        case .glucose: Text("Glucose")
        case .pulse: Text("Pulse")
        case nil: Text("widget.latest_measurement.header")
        }
    }

    /// A mood travels as its level and is worded as in the picker.
    private func valueText(_ latest: WatchSnapshot.LatestMeasurement) -> Text {
        guard latest.kindRaw == WidgetValueChoice.mood, let score = Int(latest.formattedValue) else {
            return Text(verbatim: latest.formattedValue)
        }
        return Text(WatchMoodLevel.title(for: score))
    }
}
