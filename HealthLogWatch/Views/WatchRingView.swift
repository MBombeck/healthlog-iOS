import SwiftUI

/// One ring as its own page, opened from "My rings" or a slot of "My
/// overview" (#370): the ring large, and the day it is about. A reading
/// opens ``WatchValueView`` instead.
struct WatchRingView: View {
    @Environment(WatchConnectivityClient.self) private var client
    let kind: WidgetRingKind

    /// The ring stands alone on this page and carries the large number.
    private static let diameter: CGFloat = 104

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text(verbatim: item(at: Date()).name))
        }
    }

    @ViewBuilder
    private var content: some View {
        if !client.hasReceived {
            WatchMessageState(title: "Syncing…", systemImage: "arrow.triangle.2.circlepath")
        } else if !client.signedIn {
            WatchMessageState(title: "Sign in on your iPhone", systemImage: "iphone")
        } else {
            TimelineView(.everyMinute) { context in
                ScrollView {
                    ring(item(at: context.date))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, HLSpace.sm)
                }
            }
        }
    }

    private func item(at now: Date) -> WidgetRingItem {
        WatchRingBoard.item(
            kind, snapshot: client.snapshot, frame: client.snapshot.doseFrame(at: now, tracker: client.doseTracker)
        )
    }

    private func ring(_ item: WidgetRingItem) -> some View {
        let style = WidgetRingStyle(surface: .watchHealthScore)
        return VStack(spacing: HLSpace.sm) {
            WidgetClosedRing(item: item, diameter: Self.diameter, style: style) {
                WidgetRingNumber(value: item.value, size: 33, barWidth: 18, style: style)
            }
            Text(verbatim: item.detail)
                .font(.hlFootnote)
                .foregroundStyle(LAColor.textSecondary)
        }
        .widgetSpoken(item.spoken)
    }
}
