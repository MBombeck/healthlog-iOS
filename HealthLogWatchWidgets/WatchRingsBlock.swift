import SwiftUI
import WidgetKit

/// "My rings" on the Watch in one of its sizes (#370). The widget and the
/// tests draw this one view, so what is tested is what the face shows.
struct WatchRingsBlock: View {
    enum Size: CaseIterable {
        case circular, corner, inline, rectangular
    }

    @Environment(\.widgetRenderingMode) private var renderingMode
    let kinds: [WidgetRingKind]
    let look: WidgetRingLook
    let snapshot: WatchSnapshot
    let frame: WatchDoseFrame
    let size: Size
    var words = WatchWidgetWords()

    private var items: [WidgetRingItem] {
        kinds.map { WatchRingBoard.item($0, snapshot: snapshot, frame: frame, words: words) }
    }

    private var first: WidgetRingContent {
        WatchRingBoard.content(kinds.first ?? .health, snapshot: snapshot, frame: frame, words: words)
    }

    var body: some View {
        switch size {
        case .circular: WidgetSmallRing(content: first, form: .circular, surface: .watchHealthScore)
        case .corner: WidgetSmallRing(content: first, form: .corner, surface: .watchHealthScore)
        case .inline: if let item = items.first { inline(item) }
        case .rectangular:
            WidgetRingsView(
                items: items, look: look, size: .rectangle,
                style: WidgetRingStyle(tint: WidgetTint(renderingMode), surface: .watchHealthScore)
            )
        }
    }

    /// "Sleep 82", always with the name: a line has no ring to look at. The
    /// count of the doses stands with their state instead, "2/2, Tue 23:30
    /// Lisinopril": alone it could pass for a finished day.
    private func inline(_ item: WidgetRingItem) -> some View {
        Label {
            if item.state != nil {
                ViewThatFits(in: .horizontal) {
                    if let value = item.value { Text(verbatim: "\(value), \(item.detail)") }
                    Text(verbatim: item.detail)
                }
            } else {
                Text(verbatim: "\(item.name) \(item.value ?? WidgetRingContent.missing)\(item.note.map { ", \($0)" } ?? "")")
            }
        } icon: {
            Image(systemName: item.symbol)
        }
        .privacySensitive(item.value != nil || item.isDetailPrivate)
        .widgetSpoken(item.spoken)
    }
}
