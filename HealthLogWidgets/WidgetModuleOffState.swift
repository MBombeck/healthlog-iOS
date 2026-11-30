import SwiftUI
import WidgetKit

/// **What a widget shows while its module is switched off.**
///
/// A widget on the Home Screen cannot be taken away by the app, and a widget
/// the person placed must not go blank without a word. So the next-dose,
/// compliance and mood widgets keep their header and say, calmly, that the
/// module is off and where it comes back. No dose, no ring, no button: the
/// provider sees the off state in the App Group mirror (``ModuleStateMirror``)
/// and builds no frame with data. A tap opens the app as any widget tap does.
struct WidgetModuleOffState: View {
    @Environment(\.widgetFamily) private var family
    let module: ModuleKey
    let title: Text
    let symbol: String
    let surface: WidgetSurface

    var body: some View {
        switch family {
        case .accessoryCircular:
            Image(systemName: "moon.zzz")
                .font(.title3)
                .widgetLayer(.statusSymbol, in: surface)
                .accessibilityElement()
                .accessibilityLabel(Text(LocalizedStringKey(WidgetModuleGate.titleKey(module))))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
                Label {
                    Text(LocalizedStringKey(WidgetModuleGate.titleKey(module)))
                } icon: {
                    Image(systemName: "moon.zzz")
                        .widgetLayer(.statusSymbol, in: surface)
                }
                .font(.headline)
                .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
                WidgetHeader(title: title, symbol: symbol, surface: surface)
                Spacer(minLength: 0)
                Text(LocalizedStringKey(WidgetModuleGate.titleKey(module)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LAColor.text)
                    .lineLimit(2)
                Text("widget.module_off.hint")
                    .font(.caption)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
