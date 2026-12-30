import SwiftUI

/// The page of a metric that is a notification from the person's watch
/// (#274): a list of the days it came, in place of a chart. Such a
/// reading has no size, so a line through it, a mean or a change said
/// something that is not there.
///
/// The rows are those of the "Device health notifications" card on the
/// overview; the title of the page already names the notification, so each
/// row leads with its day.
struct DeviceEventsBlock: View {
    let kind: MetricKind
    /// The server's name of the notification.
    let eventType: String
    let range: ChartDetailStore.Range
    let store: RhythmEventsStore?

    /// Older ones are in the list behind "All readings" right below.
    nonisolated static let rowLimit = 10

    static let emptyIdentifier = "insights.deviceEvents.empty"

    var body: some View {
        HLCard("Device health notifications") {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                content
                if kind == .hypertensionEvent {
                    HypertensionNoticeNote()
                } else {
                    DeviceEventsDisclaimer()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("insights.deviceEvents")
    }

    @ViewBuilder
    private var content: some View {
        let events = Self.events(store?.events ?? [], type: eventType, range: range, now: .now)
        if !events.isEmpty {
            ForEach(events.prefix(Self.rowLimit)) { event in
                DeviceEventRow(event: event, leadsWithDay: true)
            }
        } else if let store, store.response == nil, store.error != nil {
            HLBlockFailure { await store.load() }
        } else if store?.isLoading == true, store?.response == nil {
            HLBlockLoading(rows: 1)
        } else {
            HLEmptyNote("insights.deviceEvents.emptyRange")
                .accessibilityIdentifier(Self.emptyIdentifier)
        }
    }

    /// The notifications of one type in the chosen period, newest first.
    nonisolated static func events(
        _ events: [RhythmEventsDTO.Event],
        type: String,
        range: ChartDetailStore.Range,
        now: Date
    ) -> [RhythmEventsDTO.Event] {
        let start = now.addingTimeInterval(-Double(range.rawValue) * 86400)
        return events
            .filter { $0.type == type && $0.occurredAt >= start }
            .sorted { $0.occurredAt > $1.occurredAt }
    }
}

/// What the hypertension notification is and is not, with its source. Beside
/// every place that shows one, since the word alone reads like a finding.
struct HypertensionNoticeNote: View {
    nonisolated static let topic = MedicalSourceTopic.metric(.hypertensionEvent)

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            Text("sources.method.hypertensionNotification")
                .hlText(.note)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("insights.hypertensionNotice.note")
            HLSourcesLink(topic: Self.topic)
        }
    }
}

/// Loads the watch notifications a metric page shows: its own list, or the
/// marks on the blood pressure chart. Every other page never asks.
struct DeviceEventsLoad: ViewModifier {
    let kind: MetricKind
    let store: RhythmEventsStore?

    nonisolated static func reads(_ kind: MetricKind) -> Bool {
        kind == .bloodPressure || kind.deviceEventType != nil
    }

    func body(content: Content) -> some View {
        content.hlFreshTask(id: kind) {
            guard Self.reads(kind), let store else { return true }
            await store.load()
            return LoadFreshness.arrived(store.error)
        }
    }
}
