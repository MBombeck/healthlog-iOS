import SwiftUI
import WidgetKit

/// "My overview" in its three sizes (#370, #379), built from the ring
/// blocks. The action at the end of a line comes from the widget, which
/// knows the intent behind it.
struct WidgetOverviewView<Action: View>: View {
    enum Size {
        case small, medium, large

        /// The most slots a size holds.
        var maximum: Int {
            switch self {
            case .small: 3
            case .medium: 4
            case .large: 6
            }
        }

        fileprivate var rings: WidgetRingsView.Size {
            switch self {
            case .small: .small
            case .medium: .medium
            case .large: .large
            }
        }
    }

    let slots: [WidgetOverviewSlot]
    let size: Size
    var style = WidgetRingStyle(surface: .overview)
    @ViewBuilder let action: (WidgetOverviewSlot, WidgetOverviewSlot.Action) -> Action

    @Environment(\.redactionReasons) private var redaction

    static var lead: CGFloat {
        44
    }

    var body: some View {
        GeometryReader { proxy in
            let style = scaled(proxy.size)
            Group {
                switch size {
                case .small: small(style)
                case .medium: medium(style)
                case .large: large(style)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func scaled(_ box: CGSize) -> WidgetRingStyle {
        var style = style
        style.scale = WidgetRingsView.scale(size.rings, in: box)
        return style
    }

    private var shown: [WidgetOverviewSlot] {
        Array(slots.prefix(size.maximum))
    }

    private func small(_ style: WidgetRingStyle) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { slot in
                field(slot, lead: 36, showsDetail: false, style).frame(maxHeight: .infinity)
            }
        }
    }

    private func medium(_ style: WidgetRingStyle) -> some View {
        let lines = stride(from: 0, to: shown.count, by: 2).map { Array(shown[$0 ..< min($0 + 2, shown.count)]) }
        // The same room above, between and below the lines.
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 16 * style.scale) {
                    ForEach(line) { slot in
                        field(slot, lead: Self.lead, showsDetail: true, style).frame(maxWidth: .infinity)
                    }
                    // A slot without a neighbour keeps its column.
                    if line.count == 1, shown.count > 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private func large(_ style: WidgetRingStyle) -> some View {
        let plan = WidgetOverviewPlan.arrange(shown)
        return VStack(spacing: 0) {
            if !plan.rings.isEmpty {
                WidgetRingTowers(items: plan.rings.map { hides ? $0.hidden : $0 }, style: style)
                    // The lines below take what is left, never the names here.
                    .fixedSize(horizontal: false, vertical: true)
                if !plan.lines.isEmpty {
                    style.hairline.frame(height: 1).padding(.vertical, 12 * style.scale)
                }
            }
            ForEach(plan.lines) { slot in
                line(slot, style).frame(maxHeight: .infinity)
            }
        }
    }

    private var hides: Bool {
        redaction.contains(.privacy)
    }

    // MARK: Pieces

    @ViewBuilder
    private func leading(_ slot: WidgetOverviewSlot, diameter: CGFloat, _ style: WidgetRingStyle) -> some View {
        switch slot.lead {
        case let .ring(item):
            WidgetClosedRing(item: hides ? item.hidden : item, diameter: diameter * style.scale, style: style) {
                WidgetRingSymbol(name: item.symbol, side: diameter * 0.36 * style.scale)
            }
        case let .symbol(name):
            WidgetRingSymbol(name: name, side: diameter * 0.45 * style.scale)
                .widgetLayer(.headerIcon, in: style.surface)
                .frame(width: diameter * style.scale, height: diameter * style.scale)
                .background(Circle().fill(LAColor.text.opacity(style.tint.keepsStatusColor ? 0.12 : WidgetTintPolicy.tintedTrackOpacity)))
        }
    }

    private func field(
        _ slot: WidgetOverviewSlot,
        lead: CGFloat,
        showsDetail: Bool,
        _ style: WidgetRingStyle
    ) -> some View {
        WidgetLeadField(
            name: slot.name, isNamePrivate: slot.isNamePrivate, value: slot.value,
            detail: showsDetail ? slot.detail : nil,
            bandSymbol: hides ? nil : slot.ring.flatMap(style.bandSymbol), style: style
        ) {
            leading(slot, diameter: lead, style)
        }
        .widgetSpoken(slot.spoken)
        .modifier(WidgetPageLink(url: slot.link, style: style))
    }

    /// One slot across the full width: lead, name over its line, and the
    /// value or the action at the end.
    private func line(_ slot: WidgetOverviewSlot, _ style: WidgetRingStyle) -> some View {
        HStack(spacing: 12 * style.scale) {
            HStack(spacing: 12 * style.scale) {
                leading(slot, diameter: Self.lead, style)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: slot.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LAColor.text)
                        .privacySensitive(slot.isNamePrivate)
                    if let detail = slot.rowDetail {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(LAColor.textSecondary)
                            .privacySensitive(slot.isNamePrivate)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(WidgetRingFont.nameMinimumScale)
                .frame(maxWidth: .infinity, alignment: .leading)
                if slot.action == nil {
                    if !hides, let symbol = slot.ring.flatMap(style.bandSymbol) {
                        WidgetRingSymbol(name: symbol, side: 14 * style.scale)
                            .widgetLayer(.statusSymbol, in: style.surface)
                    }
                    WidgetRingNumber(value: slot.value, size: 20, style: style).fixedSize()
                }
            }
            .widgetSpoken(slot.spoken)
            .modifier(WidgetPageLink(url: slot.link, style: style))
            if let action = slot.action {
                self.action(slot, action)
                    .frame(width: 124 * style.scale)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
