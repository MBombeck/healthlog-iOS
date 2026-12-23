import SwiftUI

/// The day curve on the SpO2 and HRV pages (server 1.51.0, #215, web
/// pulse page look): one local day of readings in ten-minute buckets with the
/// day navigator, drawn by the pulse day curve's own chart
/// (``IntradayPulseChartView``) and stepper.
///
/// Shown only when the server lists `insights.vital-intraday`; a 1.50 server
/// never gets the request. When the day the card opens on holds no sample at
/// all (an HRV day the switched-off recovery module withholds included), or
/// the server refuses the read, there is no card, as on the web. Once the
/// person steps to another day, an empty day keeps the card with the quiet
/// "not enough readings" line, like a day with fewer than three buckets.
struct IntradayVitalBlock: View {
    let kind: IntradayVitalDTO.Kind

    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.appContainer) private var appContainer
    @State private var store: IntradayVitalStore?

    private var zone: TimeZone {
        settingsStore.resolvedProfileTimeZone
    }

    /// The placement gate, pure for the tests: the SpO2 and HRV pages only,
    /// and only on a server that lists the key.
    nonisolated static func kind(for metric: MetricKind, featureKeys: String?) -> IntradayVitalDTO.Kind? {
        guard ServerFeatureKeys.isOpen(.vitalIntraday, in: featureKeys) else { return nil }
        return IntradayVitalDTO.Kind(metric: metric)
    }

    var body: some View {
        Group {
            if let store, store.hidesCard {
                EmptyView()
            } else if let store, store.hasSettledOnce || store.day != nil {
                card(store)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, HLLayout.cardInset)
                    .accessibilityIdentifier(identifier + ".loading")
            }
        }
        .task(id: kind) {
            guard let current = resolvedStore() else { return }
            await current.load(in: zone)
        }
    }

    private var identifier: String {
        "insights.metric.\(kind.rawValue).intraday"
    }

    private func resolvedStore() -> IntradayVitalStore? {
        if let store, store.kind == kind { return store }
        guard let api = appContainer?.api else { return nil }
        let created = IntradayVitalStore(kind: kind, repo: IntradayVitalRepository(api: api))
        store = created
        return created
    }

    // MARK: - Card

    private func card(_ store: IntradayVitalStore) -> some View {
        HLCard("insights.intraday.title") {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                navigator(store)
                caption(store)
                content(store)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private func navigator(_ store: IntradayVitalStore) -> some View {
        HLStepperHeader(
            verbatim: dayLabel(store),
            previousLabel: "insights.intraday.previousDay",
            nextLabel: "insights.intraday.nextDay",
            canGoNext: !store.isOnToday(in: zone),
            identifier: identifier,
            previous: { Task { await store.goToPreviousDay(in: zone) } },
            next: { Task { await store.goToNextDay(in: zone) } }
        )
    }

    /// The HRV statistic the server picked for the day, then the hourly note
    /// or the coverage of a day with gaps, like the pulse card.
    @ViewBuilder
    private func caption(_ store: IntradayVitalStore) -> some View {
        if let day = store.day, day.hasCurve {
            if let key = Self.statisticKey(day.hrvStatistic) {
                Text(key)
                    .hlText(.rowSubtitle)
                    .accessibilityIdentifier(identifier + ".statistic")
            }
            if day.chartDay.grain == .hourly {
                Text("insights.intraday.hourlyNote")
                    .hlText(.rowSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let coverage = IntradayPulseMath.coverage(day.series, bucketMinutes: day.bucketMinutes) {
                Group {
                    if coverage.readingCount == 1 {
                        Text("insights.intraday.coverage.one \(coverage.hours)")
                    } else {
                        Text("insights.intraday.coverage.many \(coverage.readingCount) \(coverage.hours)")
                    }
                }
                .hlText(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    nonisolated static func statisticKey(_ statistic: IntradayVitalDTO.HRVStatistic?) -> LocalizedStringKey? {
        switch statistic {
        case .sdnn: "insights.intraday.series.hrvSdnn"
        case .rmssd: "insights.intraday.series.hrvRmssd"
        case nil: nil
        }
    }

    @ViewBuilder
    private func content(_ store: IntradayVitalStore) -> some View {
        if let day = store.day, day.hasCurve {
            IntradayPulseChartView(day: day.chartDay, metric: kind.metric, seriesName: seriesName(day))
        } else if store.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: HLChartStyle.heightRegular)
        } else if store.loadFailed {
            HLLinkButton("insights.intraday.loadFailed", systemImage: "arrow.clockwise", alignment: .leading) {
                Task { await store.refresh(in: zone) }
            }
            .accessibilityIdentifier(identifier + ".retry")
        } else {
            HLEmptyNote(Self.emptyKey(kind))
                .accessibilityIdentifier(identifier + ".empty")
        }
    }

    nonisolated static func emptyKey(_ kind: IntradayVitalDTO.Kind) -> LocalizedStringKey {
        switch kind {
        case .spo2: "insights.intraday.vital.empty.spo2"
        case .hrv: "insights.intraday.vital.empty.hrv"
        }
    }

    private func seriesName(_ day: IntradayVitalDTO) -> String {
        switch day.hrvStatistic {
        case .sdnn: String(localized: "insights.intraday.series.hrvSdnn")
        case .rmssd: String(localized: "insights.intraday.series.hrvRmssd")
        case nil: kind.metric.displayName
        }
    }

    // MARK: - Labels

    private func dayLabel(_ store: IntradayVitalStore) -> String {
        if store.isOnToday(in: zone) { return String(localized: "insights.intraday.today") }
        let key = store.visibleDateKey(in: zone)
        guard let date = IntradayPulseMath.date(forDayKey: key, in: zone) else { return key }
        return HLDateFormat.dayMonth(date)
    }
}
