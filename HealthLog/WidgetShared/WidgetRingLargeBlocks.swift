import SwiftUI
import WidgetKit

// The large size of "My rings" (#379). iPhone and iPad only.

/// The nested arcs with a table of names and numbers at their starts.
struct WidgetRingLargeArcs: View {
    let items: [WidgetRingItem]
    let box: CGSize
    let style: WidgetRingStyle

    private var isSingle: Bool {
        items.count == 1
    }

    /// With four values the names need the line for themselves.
    private var showsDetail: Bool {
        items.count < 4
    }

    private var numberSize: CGFloat {
        switch items.count {
        case 2: 22
        case 4: 18
        default: 20
        }
    }

    var body: some View {
        if let layout = WidgetArcLayout.make(.large, count: items.count)?.scaled(by: style.scale) {
            let left = box.width - layout.diameter
            let top = (box.height - layout.diameter) / 2
            let rowHeight = (showsDetail ? 32 : 28) * style.scale
            ZStack(alignment: .topLeading) {
                WidgetRingArcs(items: items, layout: layout, style: style)
                    .overlay {
                        if isSingle, let item = items.first {
                            WidgetRingNumber(value: item.value, size: 60, barWidth: 28, style: style)
                                .minimumScaleFactor(0.5)
                                .frame(width: layout.diameter * 0.66)
                                .accessibilityHidden(true)
                        }
                    }
                    .offset(x: left, y: top)
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    WidgetRingRow(
                        item: item,
                        numberSize: (item.value?.count ?? 0) > 5 ? numberSize - 3 : numberSize,
                        showsNumber: !isSingle,
                        showsDetail: showsDetail,
                        style: style
                    )
                    .frame(width: left + layout.startEdge(spacing: 8 * style.scale), height: rowHeight)
                    .offset(y: top + layout.centre(index) - rowHeight / 2)
                }
            }
            .frame(width: box.width, height: box.height, alignment: .topLeading)
        }
    }
}

/// The first ring large, the others as rows under it.
struct WidgetRingLargeLead: View {
    let items: [WidgetRingItem]
    let style: WidgetRingStyle

    private static let rowHeight: CGFloat = 44

    private var diameter: CGFloat {
        items.count > 3 ? 172 : 200
    }

    var body: some View {
        VStack(spacing: 0) {
            WidgetRingLead(item: items[0], diameter: diameter, numberSize: 52, style: style)
                .frame(maxHeight: .infinity)
            if items.count > 1 {
                WidgetRingColumn(
                    items: Array(items.dropFirst()),
                    height: Self.rowHeight * CGFloat(items.count - 1) * style.scale,
                    style: style
                )
            }
        }
    }
}

/// Up to three rings as rows with what is known about each, four and more as
/// two lines of rings. A ring never grows to fill the space.
struct WidgetRingLargeRows: View {
    let items: [WidgetRingItem]
    let style: WidgetRingStyle

    var body: some View {
        if items.count > 3 {
            // Four stand two and two, five three and two.
            let first = items.count == 4 ? 2 : 3
            VStack(spacing: 0) {
                WidgetRingTowers(items: Array(items.prefix(first)), style: style).frame(maxHeight: .infinity)
                WidgetRingTowers(items: Array(items.dropFirst(first)), style: style).frame(maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(item)
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .top) {
                            if index > 0 { style.hairline.frame(height: 1) }
                        }
                }
            }
        }
    }

    private func row(_ item: WidgetRingItem) -> some View {
        HStack(spacing: 16 * style.scale) {
            WidgetClosedRing(item: item, diameter: WidgetRingTower.diameter * style.scale, style: style) {
                WidgetRingNumber(value: item.value, size: (item.value?.count ?? 0) > 3 ? 18 : 22, style: style)
            }
            VStack(alignment: .leading, spacing: 2 * style.scale) {
                HStack(spacing: 5 * style.scale) {
                    WidgetRingSymbol(name: item.symbol, side: 16 * style.scale)
                    Text(verbatim: item.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LAColor.text)
                    if let symbol = style.bandSymbol(item) {
                        WidgetRingSymbol(name: symbol, side: 14 * style.scale)
                            .widgetLayer(.statusSymbol, in: style.surface)
                    }
                }
                Text(verbatim: item.detail)
                    .font(.caption)
                    .foregroundStyle(LAColor.textSecondary)
                if let line = item.line {
                    Text(verbatim: line)
                        .font(.caption)
                        .foregroundStyle(LAColor.textSecondary)
                        .privacySensitive()
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(WidgetRingFont.nameMinimumScale)
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.trend.count >= 2 {
                WidgetSparkline(trend: points(item), tint: style.tint, surface: style.surface)
                    .frame(width: 84 * style.scale, height: 44 * style.scale)
            }
        }
        .widgetSpoken(item.spoken)
        .modifier(WidgetPageLink(url: item.kind.link, style: style))
    }

    /// One value per day, so the days stand at equal distances.
    private func points(_ item: WidgetRingItem) -> [WidgetSnapshot.MetricGlance.TrendPoint] {
        item.trend.enumerated().map {
            .init(date: Date(timeIntervalSinceReferenceDate: Double($0.offset) * 86400), value: $0.element)
        }
    }
}
