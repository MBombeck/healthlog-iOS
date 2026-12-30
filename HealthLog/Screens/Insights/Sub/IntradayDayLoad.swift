import SwiftUI

/// Reads the day curve of the pulse, SpO2 or HRV page from the page, which is
/// always there. The block itself is empty on a day without readings, and
/// SwiftUI starts no read on an empty view: hung on the block, the read ran
/// once and a morning without values kept the card away until a restart.
///
/// Today's curve grows by the hour, so a page that comes back later asks
/// again (``LoadFreshness``). Every other page asks for nothing.
struct IntradayDayLoad: ViewModifier {
    let kind: MetricKind
    /// The page's store of the SpO2 or HRV day, made here on the first read.
    @Binding var vital: IntradayVitalStore?

    @Environment(IntradayPulseStore.self) private var pulse: IntradayPulseStore?
    @Environment(SettingsStore.self) private var settingsStore: SettingsStore?
    @Environment(\.appContainer) private var appContainer
    /// Turns of the day this page has stood open for. Nothing else redraws a
    /// page left lying on the table, and yesterday's curve would stay.
    @State private var dayTurns = 0

    /// A new day in the profile's time zone is asked for at once. The
    /// capability keys can arrive after the page did.
    private struct Key: Equatable {
        let kind: MetricKind
        let zone: String
        let today: String
        let vital: IntradayVitalDTO.Kind?
        let dayTurns: Int
    }

    func body(content: Content) -> some View {
        let zone = settingsStore?.resolvedProfileTimeZone ?? .current
        let vitalKind = IntradayVitalBlock.kind(for: kind, featureKeys: ServerFeatureKeys.observed.value)
        let key = Key(
            kind: kind,
            zone: zone.identifier,
            today: IntradayPulseMath.dayKey(in: zone),
            vital: vitalKind,
            dayTurns: dayTurns
        )
        content.hlFreshTask(id: key) {
            if IntradayPulseBlock.isAvailable(for: kind), let pulse {
                return await pulse.load(in: zone)
            }
            guard let vitalKind, let store = vitalStore(vitalKind) else { return true }
            return await store.load(in: zone)
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                dayTurns += 1
            }
        }
    }

    private func vitalStore(_ kind: IntradayVitalDTO.Kind) -> IntradayVitalStore? {
        if let vital, vital.kind == kind { return vital }
        guard let api = appContainer?.api else { return nil }
        let created = IntradayVitalStore(kind: kind, repo: IntradayVitalRepository(api: api))
        vital = created
        return created
    }
}

extension InsightsMetricScreen {
    /// Pull to refresh: the day on screen, read anew.
    func loadIntradayDay() async {
        let zone = settingsStore.resolvedProfileTimeZone
        if IntradayPulseBlock.isAvailable(for: kind) {
            await appContainer?.serverStatsStores.intradayPulse.load(in: zone)
        } else {
            await intradayVitalStore?.load(in: zone)
        }
    }
}
