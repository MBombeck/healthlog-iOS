import SwiftUI
import WidgetKit

// "My rings" in its sizes (#379): which blocks stand where for each look.
// The blocks themselves are in `WidgetRingBlocks.swift`. The rectangle is the
// one the Watch can draw as well.

/// The rings of one widget in the size it was placed in.
struct WidgetRingsView: View {
    enum Size {
        case small, medium, large, rectangle
    }

    let items: [WidgetRingItem]
    let look: WidgetRingLook
    let size: Size
    var style = WidgetRingStyle()

    @Environment(\.redactionReasons) private var redaction

    /// The content box the measurements are given for, without the margins.
    nonisolated static func reference(_ size: Size) -> CGSize {
        switch size {
        case .small: CGSize(width: 126, height: 126)
        case .medium: CGSize(width: 306, height: 126)
        case .large: CGSize(width: 306, height: 322)
        // Each rectangle has its own measurements, so nothing scales.
        case .rectangle: .zero
        }
    }

    nonisolated static func scale(_ size: Size, in box: CGSize) -> CGFloat {
        let reference = reference(size)
        guard reference.width > 0, box.width > 0, box.height > 0 else { return 1 }
        return min(box.width / reference.width, box.height / reference.height)
    }

    /// The most rings a look can hold in a size.
    nonisolated static func maximum(_ size: Size, look: WidgetRingLook) -> Int {
        switch (size, look) {
        case (.large, .sideBySide): 6
        case (.large, .nested), (.large, .large): 4
        case (.small, _), (.medium, _), (.rectangle, _): 3
        }
    }

    private var shown: [WidgetRingItem] {
        let items = Array(items.prefix(Self.maximum(size, look: look)))
        return redaction.contains(.privacy) ? items.map(\.hidden) : items
    }

    var body: some View {
        GeometryReader { proxy in
            content(in: proxy.size, style: scaled(proxy.size))
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // The places are locked to the rings, so the lines beside them can
        // follow the text size only a little way. VoiceOver says them all.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func scaled(_ box: CGSize) -> WidgetRingStyle {
        var style = style
        style.scale = Self.scale(size, in: box)
        return style
    }

    @ViewBuilder
    private func content(in box: CGSize, style: WidgetRingStyle) -> some View {
        switch size {
        case .small: small(box, style)
        case .medium: medium(style)
        case .large: large(box, style)
        case .rectangle: rectangle(box, style)
        }
    }

    // MARK: Small

    @ViewBuilder
    private func small(_ box: CGSize, _ style: WidgetRingStyle) -> some View {
        if shown.count == 1, let item = shown.first {
            WidgetRingLead(item: item, diameter: 104, numberSize: 27, style: style)
        } else if look == .nested, let layout = WidgetArcLayout.make(.small, count: shown.count) {
            smallArcs(box, layout.scaled(by: style.scale), style)
        } else if look == .large, let first = shown.first {
            VStack(spacing: 0) {
                WidgetClosedRing(item: first, diameter: 84 * style.scale, style: style) {
                    WidgetRingNumber(value: first.value, size: 22, style: style)
                }
                .widgetSpoken(first.spoken)
                Spacer(minLength: 0)
                HStack(spacing: 6 * style.scale) {
                    ForEach(shown.dropFirst()) { item in
                        VStack(spacing: 0) {
                            Text(verbatim: item.name)
                                .font(WidgetRingFont.detail)
                                .foregroundStyle(LAColor.textSecondary)
                            WidgetRingNumber(value: item.value, size: 15, barWidth: 12, style: style)
                                .frame(minHeight: 19 * style.scale)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(WidgetRingFont.nameMinimumScale)
                        .frame(maxWidth: .infinity)
                        .widgetSpoken(item.spoken)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { item in
                    WidgetRingField(item: item, diameter: 36, style: style)
                        .frame(maxHeight: .infinity)
                }
            }
        }
    }

    /// The arcs with symbol and number at the start of each.
    private func smallArcs(_ box: CGSize, _ layout: WidgetArcLayout, _ style: WidgetRingStyle) -> some View {
        let left = box.width - layout.diameter
        let top = (box.height - layout.diameter) / 2
        let lineHeight = 16 * style.scale
        return ZStack(alignment: .topLeading) {
            WidgetRingArcs(items: shown, layout: layout, style: style)
                .offset(x: left, y: top)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 3 * style.scale) {
                    WidgetRingSymbol(name: item.symbol, side: 12 * style.scale)
                    WidgetRingNumber(
                        value: item.value, size: (item.value?.count ?? 0) > 5 ? 11.4 : 14, barWidth: 12, style: style
                    )
                    .fixedSize()
                }
                .frame(
                    width: left + layout.startEdge(spacing: 5 * style.scale), height: lineHeight, alignment: .trailing
                )
                .widgetSpoken(item.spoken)
                .offset(y: top + layout.centre(index) - lineHeight / 2)
            }
        }
        .frame(width: box.width, height: box.height, alignment: .topLeading)
    }

    // MARK: Medium

    @ViewBuilder
    private func medium(_ style: WidgetRingStyle) -> some View {
        let height = Self.reference(.medium).height * style.scale
        if shown.count == 1, let item = shown.first {
            WidgetRingLead(item: item, diameter: 126, numberSize: 33, style: style)
        } else if look == .nested, let layout = WidgetArcLayout.make(.medium, count: shown.count) {
            HStack(spacing: 24 * style.scale) {
                mediumArcs(layout.scaled(by: style.scale), style)
                WidgetRingColumn(items: shown, height: height, style: style)
            }
        } else if look == .large, let first = shown.first {
            HStack(spacing: 24 * style.scale) {
                WidgetRingLead(item: first, diameter: 126, numberSize: 33, style: style)
                WidgetRingColumn(items: Array(shown.dropFirst()), height: height, style: style)
            }
        } else {
            WidgetRingTowers(items: shown, style: style)
        }
    }

    private func mediumArcs(_ layout: WidgetArcLayout, _ style: WidgetRingStyle) -> some View {
        let side = 13 * style.scale
        return WidgetRingArcs(items: shown, layout: layout, style: style)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        WidgetRingSymbol(name: item.symbol, side: side)
                            .offset(x: layout.startEdge(spacing: 5 * style.scale) - side, y: layout.centre(index) - side / 2)
                    }
                }
                .accessibilityHidden(true)
            }
    }

    // MARK: Large

    @ViewBuilder
    private func large(_ box: CGSize, _ style: WidgetRingStyle) -> some View {
        #if os(watchOS)
            EmptyView()
        #else
            if look == .nested {
                WidgetRingLargeArcs(items: shown, box: box, style: style)
            } else if look == .large || shown.count == 1 {
                WidgetRingLargeLead(items: shown, style: style)
            } else {
                WidgetRingLargeRows(items: shown, style: style)
            }
        #endif
    }

    // MARK: Rectangle

    /// The Lock Screen rectangle and the Watch's. Two values can be nested;
    /// with three no symbol fits at the arcs, so they stand side by side.
    @ViewBuilder
    private func rectangle(_ box: CGSize, _ style: WidgetRingStyle) -> some View {
        let arcs = WidgetArcLayout.rectangle(height: box.height)
        if look == .nested, let layout = WidgetArcLayout.make(arcs, count: shown.count) {
            let wide = box.width - layout.diameter - 8 >= 110
            HStack(spacing: wide ? 10 : 8) {
                rectangleArcs(layout, style)
                // One line per ring where every name fits beside its number.
                ViewThatFits(in: .horizontal) {
                    if wide { rectangleLines(wide: true, style) }
                    rectangleLines(wide: false, style)
                }
                .frame(height: layout.diameter)
            }
        } else if shown.count == 1, let item = shown.first {
            HStack(spacing: 10) {
                rectangleRing(item, in: box, style)
                HStack(spacing: 4) {
                    WidgetRingLabels(item: item, minimumScale: WidgetRingFont.rectangleMinimumScale)
                    if let symbol = item.state ?? style.bandSymbol(item) {
                        WidgetRingSymbol(name: symbol, side: 13).widgetLayer(.statusSymbol, in: style.surface)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .widgetSpoken(item.spoken)
        } else {
            HStack(spacing: 0) {
                ForEach(shown) { item in
                    VStack(spacing: 4) {
                        rectangleRing(item, in: box, style)
                        HStack(spacing: 2) {
                            WidgetRingSymbol(name: item.symbol, side: 13)
                            rectangleMark(item, style)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .widgetSpoken(item.spoken)
                }
            }
        }
    }

    /// What stands beside a ring's symbol: the day of a number that is not
    /// from today, or the band's shape where its colour is gone.
    @ViewBuilder
    private func rectangleMark(_ item: WidgetRingItem, _ style: WidgetRingStyle) -> some View {
        if let note = item.note {
            Text(verbatim: note)
                .font(WidgetRingFont.detail)
                .foregroundStyle(LAColor.textSecondary)
                .lineLimit(1)
        } else if let symbol = style.bandSymbol(item) {
            WidgetRingSymbol(name: symbol, side: 11).widgetLayer(.statusSymbol, in: style.surface)
        }
    }

    private func rectangleLines(wide: Bool, _ style: WidgetRingStyle) -> some View {
        VStack(spacing: 0) {
            ForEach(shown) { item in
                rectangleLine(item, wide: wide, style)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .widgetSpoken(item.spoken)
            }
        }
    }

    private func rectangleRing(_ item: WidgetRingItem, in box: CGSize, _ style: WidgetRingStyle) -> some View {
        // On the smallest Watch three rings step down, so they do not touch.
        let diameter = min(48, (box.width - 16) / 3)
        return WidgetClosedRing(item: item, diameter: diameter, style: style) {
            WidgetRingNumber(value: item.value, size: (item.value?.count ?? 0) > 3 ? 11 : 15, barWidth: 12, style: style)
                .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                .frame(width: diameter - 14)
        }
    }

    private func rectangleArcs(_ layout: WidgetArcLayout, _ style: WidgetRingStyle) -> some View {
        WidgetRingArcs(items: shown, layout: layout, style: style)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        WidgetRingSymbol(name: item.symbol, side: 11)
                            .offset(x: layout.startEdge(spacing: 3) - 11, y: layout.centre(index) - 5.5)
                    }
                }
                .accessibilityHidden(true)
            }
    }

    @ViewBuilder
    private func rectangleLine(_ item: WidgetRingItem, wide: Bool, _ style: WidgetRingStyle) -> some View {
        let name = Text(verbatim: item.name)
            .font(wide ? .caption : WidgetRingFont.detail)
            .lineLimit(1)
            .minimumScaleFactor(WidgetRingFont.rectangleMinimumScale)
        if wide {
            HStack(spacing: 3) {
                WidgetRingSymbol(name: item.symbol, side: 11)
                name.foregroundStyle(LAColor.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                rectangleMark(item, style)
                WidgetRingNumber(value: item.value, size: 17, barWidth: 12, style: style).fixedSize()
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    WidgetRingSymbol(name: item.symbol, side: 10)
                    name.foregroundStyle(LAColor.textSecondary)
                }
                HStack(spacing: 3) {
                    WidgetRingNumber(value: item.value, size: 15, barWidth: 12, style: style)
                    rectangleMark(item, style)
                }
                .frame(minHeight: 16)
            }
        }
    }
}

/// One ring that carries its name in it.
struct WidgetRingLead: View {
    let item: WidgetRingItem
    let diameter: CGFloat
    let numberSize: CGFloat
    let style: WidgetRingStyle

    var body: some View {
        WidgetClosedRing(item: item, diameter: diameter * style.scale, style: style) {
            VStack(spacing: 2 * style.scale) {
                HStack(spacing: 4 * style.scale) {
                    if let symbol = style.bandSymbol(item) {
                        WidgetRingSymbol(name: symbol, side: numberSize * 0.5 * style.scale)
                            .widgetLayer(.statusSymbol, in: style.surface)
                    }
                    WidgetRingNumber(value: item.value, size: numberSize, barWidth: 18, style: style)
                }
                .frame(minHeight: numberSize * 1.16 * style.scale)
                Text(verbatim: item.name)
                    .font(WidgetRingFont.detail)
                    .foregroundStyle(LAColor.textSecondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(WidgetRingFont.nameMinimumScale)
            // Inside the ring's own stroke, where a chord is still wide.
            .frame(width: diameter * 0.72 * style.scale)
        }
        .widgetSpoken(item.spoken)
        .modifier(WidgetPageLink(url: item.kind.link, style: style))
    }
}

/// Up to three towers across the full width, the outer rings at the edges.
struct WidgetRingTowers: View {
    let items: [WidgetRingItem]
    let style: WidgetRingStyle

    var body: some View {
        HStack(spacing: 0) {
            // Two rings stand in from the edges, so the gaps stay alike.
            if items.count == 2 { Spacer(minLength: 0) }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Spacer(minLength: 0) }
                WidgetRingTower(item: item, style: style)
            }
            if items.count == 2 { Spacer(minLength: 0) }
        }
    }
}
