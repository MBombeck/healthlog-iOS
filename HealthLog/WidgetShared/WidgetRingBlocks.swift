import SwiftUI
import WidgetKit

// The rings of "My rings" and "My overview" (#379): the open arcs, the
// closed ring, and the rows of name and number beside them. One set of views
// for the iPhone and the Watch, like the reading and dose blocks in
// `WidgetBlocks.swift`. Sizes are points on a 393 point wide iPhone and come
// in scaled (`scale`), because the arcs, their labels and the rows have to
// keep their places to each other.

/// What the ring blocks share: how the system draws, how large, and whose
/// widget it is.
struct WidgetRingStyle: Equatable {
    var tint: WidgetTint = .fullColor
    var scale: CGFloat = 1
    var surface: WidgetSurface = .healthScore
    /// Rows and rings open their own page. Only where the system allows more
    /// than one tap target.
    var opensPages = false

    func arc(_ tone: HLScoreRingTone) -> Color {
        tint.keepsStatusColor ? HLScoreBandPalette.arc(for: tone) : LAColor.text
    }

    var track: Color {
        tint.keepsStatusColor ? HLScoreBandPalette.track.color : LAColor.text.opacity(WidgetTintPolicy.tintedTrackOpacity)
    }

    var hairline: Color {
        LAColor.text.opacity(tint.keepsStatusColor ? 0.15 : 0.3)
    }

    /// The band's shape, only where its colour is gone.
    func bandSymbol(_ item: WidgetRingItem) -> String? {
        tint.keepsStatusColor ? nil : item.bandSymbol
    }

    /// The numbers and the names of the ring blocks. Their size is locked to
    /// the ring they stand at, as in every ring of the app; the lines beside
    /// it follow the text size.
    func number(_ size: CGFloat) -> Font {
        // swiftlint:disable:next dynamic_type_bypass
        .system(size: size * scale, weight: .semibold).monospacedDigit()
    }
}

/// The two lines beside or under a ring.
enum WidgetRingFont {
    static let name = Font.footnote.weight(.semibold)
    static let detail = Font.caption2
    /// How far a name shrinks before it is cut.
    static let nameMinimumScale: CGFloat = 0.8
    /// In the rectangle of the Lock Screen and the Watch, where the text steps
    /// are large and the line is short.
    static let rectangleMinimumScale: CGFloat = 0.65
}

// MARK: - Parts

/// A symbol in a square box, so every row starts at the same edge.
struct WidgetRingSymbol: View {
    let name: String
    let side: CGFloat

    /// The drawn shape keeps clear of the box by this much.
    private static let fill: CGFloat = 0.8

    var body: some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .frame(width: side * Self.fill, height: side * Self.fill)
            .frame(width: side, height: side)
            .foregroundStyle(LAColor.text)
    }
}

/// The number, or the short bar of a ring without one.
struct WidgetRingNumber: View {
    let value: String?
    let size: CGFloat
    var barWidth: CGFloat = 14
    let style: WidgetRingStyle

    var body: some View {
        if let value {
            Text(verbatim: value)
                .font(style.number(size))
                .foregroundStyle(LAColor.text)
                .lineLimit(1)
                .widgetLayer(.primaryValue, in: style.surface)
                .privacySensitive()
        } else {
            Capsule()
                .fill(LAColor.textSecondary)
                .frame(width: barWidth * style.scale, height: 2.5 * style.scale)
        }
    }
}

/// The open arcs. Track first, value over it, both with round ends.
struct WidgetRingArcs: View {
    let items: [WidgetRingItem]
    /// Already scaled.
    let layout: WidgetArcLayout
    let style: WidgetRingStyle

    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let side = layout.radius(index) * 2
                arc(1, style.track).frame(width: side, height: side)
                if item.fraction > 0 {
                    arc(item.fraction, style.arc(item.tone))
                        .frame(width: side, height: side)
                        .widgetLayer(.ringProgress, in: style.surface)
                }
            }
        }
        .frame(width: layout.diameter, height: layout.diameter)
        .accessibilityHidden(true)
    }

    private func arc(_ fraction: Double, _ color: Color) -> some View {
        Circle()
            .trim(from: 0, to: WidgetArcLayout.sweep * fraction)
            .stroke(color, style: StrokeStyle(lineWidth: layout.stroke, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }
}

/// The one closed circle every widget ring is drawn with: track, and the value
/// over it from 12 o'clock.
struct WidgetRingCircle: View {
    let fraction: Double
    let colour: Color
    let track: Color
    let stroke: CGFloat
    let surface: WidgetSurface

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: stroke)
            if fraction > 0 {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(colour, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetLayer(.ringProgress, in: surface)
            }
        }
        .padding(stroke / 2)
    }
}

/// The closed ring of one value.
struct WidgetClosedRing<Centre: View>: View {
    let item: WidgetRingItem
    /// Already scaled.
    let diameter: CGFloat
    let style: WidgetRingStyle
    @ViewBuilder let centre: Centre

    /// The stroke every ring of the app has at this size.
    static func stroke(_ diameter: CGFloat, scale: CGFloat) -> CGFloat {
        max(6 * scale, diameter * 0.085)
    }

    var body: some View {
        WidgetRingCircle(
            fraction: item.fraction, colour: style.arc(item.tone), track: style.track,
            stroke: Self.stroke(diameter, scale: style.scale), surface: style.surface
        )
        .overlay { centre }
        .frame(width: diameter, height: diameter)
    }
}

/// Name and line under it.
struct WidgetRingLabels: View {
    let item: WidgetRingItem
    var alignment: HorizontalAlignment = .leading
    var showsDetail = true
    var minimumScale = WidgetRingFont.nameMinimumScale

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(verbatim: item.name)
                .font(WidgetRingFont.name)
                .foregroundStyle(LAColor.text)
            if showsDetail {
                Text(verbatim: item.detail)
                    .font(WidgetRingFont.detail)
                    .foregroundStyle(LAColor.textSecondary)
                    .privacySensitive(item.isDetailPrivate)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(minimumScale)
    }
}

/// One value as a line: symbol, name with its line, number at the end.
struct WidgetRingRow: View {
    let item: WidgetRingItem
    let numberSize: CGFloat
    var showsNumber = true
    var showsDetail = true
    let style: WidgetRingStyle

    var body: some View {
        HStack(spacing: 6 * style.scale) {
            WidgetRingSymbol(name: item.symbol, side: 16 * style.scale)
            WidgetRingLabels(item: item, showsDetail: showsDetail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsNumber {
                if let symbol = style.bandSymbol(item) {
                    WidgetRingSymbol(name: symbol, side: 14 * style.scale)
                        .widgetLayer(.statusSymbol, in: style.surface)
                }
                WidgetRingNumber(value: item.value, size: numberSize, style: style)
                    .fixedSize()
            }
        }
        .widgetSpoken(item.spoken)
        .modifier(WidgetPageLink(url: item.kind.link, style: style))
    }
}

/// Opens the page of a ring or a slot where the size has more than one tap
/// target.
struct WidgetPageLink: ViewModifier {
    let url: URL?
    let style: WidgetRingStyle

    func body(content: Content) -> some View {
        if style.opensPages, let url {
            Link(destination: url) { content.contentShape(Rectangle()) }
        } else {
            content
        }
    }
}

/// The values as rows of equal height with a hairline between them, as they
/// stand beside the nested arcs and beside the large ring.
struct WidgetRingColumn: View {
    let items: [WidgetRingItem]
    /// Already scaled.
    let height: CGFloat
    let style: WidgetRingStyle

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                WidgetRingRow(item: item, numberSize: items.count > 2 ? 20 : 22, style: style)
                    .frame(height: height / CGFloat(max(1, items.count)))
                    .overlay(alignment: .top) {
                        if index > 0 { style.hairline.frame(height: 1).offset(y: -0.5) }
                    }
            }
        }
    }
}

/// A ring with its number, name and line under it.
struct WidgetRingTower: View {
    let item: WidgetRingItem
    let style: WidgetRingStyle

    static let diameter: CGFloat = 84
    /// A name may reach a little past its ring on both sides.
    private static let nameWidth: CGFloat = 98

    var body: some View {
        VStack(spacing: 0) {
            WidgetClosedRing(item: item, diameter: Self.diameter * style.scale, style: style) {
                WidgetRingNumber(value: item.value, size: (item.value?.count ?? 0) > 3 ? 18 : 22, style: style)
            }
            HStack(spacing: 2 * style.scale) {
                if let symbol = style.bandSymbol(item) {
                    WidgetRingSymbol(name: symbol, side: 13 * style.scale)
                        .widgetLayer(.statusSymbol, in: style.surface)
                }
                Text(verbatim: item.name)
                    .font(WidgetRingFont.name)
                    .foregroundStyle(LAColor.text)
            }
            .frame(minHeight: 18 * style.scale)
            .padding(.top, 7 * style.scale)
            .frame(width: Self.nameWidth * style.scale)
            Text(verbatim: item.detail)
                .font(WidgetRingFont.detail)
                .foregroundStyle(LAColor.textSecondary)
                .privacySensitive(item.isDetailPrivate)
                .frame(width: Self.nameWidth * style.scale)
        }
        .lineLimit(1)
        .minimumScaleFactor(WidgetRingFont.nameMinimumScale)
        .frame(width: Self.diameter * style.scale)
        .widgetSpoken(item.spoken)
        .modifier(WidgetPageLink(url: item.kind.link, style: style))
    }
}

/// A round lead with name over number: the block of the small size and of
/// "My overview".
struct WidgetRingField: View {
    let item: WidgetRingItem
    let diameter: CGFloat
    var showsDetail = false
    let style: WidgetRingStyle

    var body: some View {
        WidgetLeadField(
            name: item.name, value: item.value, detail: showsDetail ? item.detail : nil, isDetailPrivate: item.isDetailPrivate,
            bandSymbol: style.bandSymbol(item), style: style
        ) {
            WidgetClosedRing(item: item, diameter: diameter * style.scale, style: style) {
                WidgetRingSymbol(name: item.symbol, side: diameter * 0.36 * style.scale)
            }
        }
        .widgetSpoken(item.spoken)
        .modifier(WidgetPageLink(url: item.kind.link, style: style))
    }
}

/// The lines of ``WidgetRingField`` with any lead.
struct WidgetLeadField<Lead: View>: View {
    let name: String
    var isNamePrivate = false
    let value: String?
    let detail: String?
    var isDetailPrivate = false
    var bandSymbol: String?
    let style: WidgetRingStyle
    @ViewBuilder let lead: Lead

    var body: some View {
        HStack(spacing: 10 * style.scale) {
            lead
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name)
                    .font(WidgetRingFont.detail)
                    .foregroundStyle(LAColor.textSecondary)
                    .privacySensitive(isNamePrivate)
                HStack(spacing: 4 * style.scale) {
                    if let bandSymbol {
                        WidgetRingSymbol(name: bandSymbol, side: 13 * style.scale)
                            .widgetLayer(.statusSymbol, in: style.surface)
                    }
                    WidgetRingNumber(value: value, size: 17, style: style)
                }
                .frame(minHeight: 20 * style.scale)
                if let detail {
                    Text(verbatim: detail)
                        .font(WidgetRingFont.detail)
                        .foregroundStyle(LAColor.textSecondary)
                        .privacySensitive(isDetailPrivate)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(WidgetRingFont.nameMinimumScale)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
