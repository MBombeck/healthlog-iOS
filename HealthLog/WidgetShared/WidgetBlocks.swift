import SwiftUI
import WidgetKit

// The small widget blocks of the Lock Screen, the watch face and the Smart
// Stack: one reading, one dose line, one ring. Both devices draw these and
// nothing of their own, so equal things have equal sizes. Privacy marking and
// the VoiceOver sentence live in here and cannot be forgotten outside.

/// The type steps of the blocks. The value is always larger than its title.
enum WidgetBlockFont {
    static let value = Font.system(.title2, design: .rounded, weight: .semibold)
    /// The value where the box has no room for the large step.
    static let valueCompact = Font.system(.title3, design: .rounded, weight: .semibold)
    static let circleValue = Font.system(.headline, design: .rounded, weight: .semibold)
    static let title = Font.caption.weight(.semibold)
    static let detail = Font.caption2
    /// A sentence in place of a value.
    static let message = Font.headline
}

struct WidgetSpoken: ViewModifier {
    @Environment(\.redactionReasons) private var redaction
    let label: WidgetSpokenLabel

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label.text(isHidden: redaction.contains(.privacy))))
    }
}

extension View {
    /// One element for VoiceOver with the block's own sentence.
    func widgetSpoken(_ label: WidgetSpokenLabel) -> some View {
        modifier(WidgetSpoken(label: label))
    }
}

/// Three lines, left aligned. In a low box the value steps down first, then
/// the last line goes; nothing is ever cut in half.
private struct WidgetLines<Lines: View>: View {
    @ViewBuilder let lines: (_ valueFont: Font, _ showsDetail: Bool) -> Lines

    var body: some View {
        ViewThatFits(in: .vertical) {
            stack(WidgetBlockFont.value, true)
            stack(WidgetBlockFont.valueCompact, true)
            stack(WidgetBlockFont.valueCompact, false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stack(_ font: Font, _ showsDetail: Bool) -> some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) { lines(font, showsDetail) }
    }
}

// MARK: - Reading

enum WidgetReadingForm: CaseIterable {
    case circular, corner, inline, rectangular
}

/// One reading in every small size. `content` is `nil` before the first one.
struct WidgetReadingBlock<Trailing: View>: View {
    let content: WidgetReadingContent?
    let empty: WidgetReadingEmpty
    let form: WidgetReadingForm
    let surface: WidgetSurface
    /// Beside the lines of the rectangle, for a small trend.
    @ViewBuilder var trailing: Trailing

    var body: some View {
        switch form {
        case .circular: circular.widgetSpoken(spoken)
        case .corner: corner.widgetSpoken(spoken)
        case .inline: inline.widgetSpoken(spoken)
        case .rectangular: rectangular.widgetSpoken(spoken)
        }
    }

    private var spoken: WidgetSpokenLabel {
        content?.spoken ?? empty.spoken
    }

    private var icon: some View {
        Image(systemName: content?.symbol ?? empty.symbol)
            .widgetLayer(.headerIcon, in: surface)
            // A face is the mood itself.
            .privacySensitive(content?.symbolIsValue == true)
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let content {
                VStack(spacing: 0) {
                    // An old value names its day, or a weight of last year reads
                    // as today's. Several stand beside each other, so the symbol
                    // stays where the day leaves it room.
                    HStack(spacing: 1) {
                        if content.pair == nil, !content.symbolIsValue,
                           content.circleDay.map(WidgetRingContent.leavesRoomForSymbol) ?? true
                        {
                            icon.font(.caption2)
                        }
                        if let day = content.circleDay {
                            Text(verbatim: day)
                                .font(WidgetBlockFont.detail)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                        }
                    }
                    .layoutPriority(1)
                    if let pair = content.pair {
                        // Two numbers take the whole circle, as one text so both
                        // lines keep one size.
                        circleValue("\(pair.upper)\n\(pair.lower)")
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    } else if content.symbolIsValue {
                        icon.font(content.circleDay == nil ? .title2 : .headline)
                    } else {
                        circleValue(content.value).lineLimit(1)
                    }
                }
                .padding(WidgetMetrics.circleInset)
            } else if empty.title != nil {
                // The chosen metric's own symbol over the dash of a missing
                // value: never another metric's number.
                VStack(spacing: 0) {
                    icon.font(.caption2)
                    Text(verbatim: WidgetRingContent.missing).font(WidgetBlockFont.circleValue)
                }
            } else {
                icon.font(.title3)
            }
        }
    }

    private func circleValue(_ text: String) -> some View {
        Text(verbatim: text)
            .font(WidgetBlockFont.circleValue)
            .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
            .widgetLayer(.primaryValue, in: surface)
            .privacySensitive()
    }

    private var inline: some View {
        Label {
            if let content {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: "\(content.title) \(content.valueLine)")
                    Text(verbatim: content.valueLine)
                    Text(verbatim: content.shortValueLine)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: empty.line)
                    Text(verbatim: empty.text)
                }
            }
        } icon: {
            icon
        }
        .privacySensitive(content != nil || empty.generalTitle != nil)
    }

    /// The value in the corner, its name and unit along the bezel.
    @ViewBuilder
    private var corner: some View {
        #if os(watchOS)
            Group {
                if let content, !content.symbolIsValue {
                    Text(verbatim: content.value)
                        .lineLimit(1)
                        .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                        .widgetLayer(.primaryValue, in: surface)
                        .privacySensitive()
                } else {
                    icon
                }
            }
            .font(.title2)
            .widgetLabel {
                Text(verbatim: content?.cornerLine ?? empty.line)
                    .privacySensitive(content.map { $0.isTitlePrivate || $0.symbolIsValue } ?? (empty.generalTitle != nil))
            }
        #else
            circular
        #endif
    }

    private var rectangular: some View {
        HStack(spacing: WidgetMetrics.stackSpacing) {
            if let content {
                WidgetLines { valueFont, showsDetail in
                    titleLine(content.title, isPrivate: content.isTitlePrivate)
                    readingLines(content, valueFont: valueFont, showsDetail: showsDetail)
                }
                trailing
            } else if let title = empty.title {
                VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
                    titleLine(title, isPrivate: empty.generalTitle != nil)
                    Text(verbatim: empty.text)
                        .font(WidgetBlockFont.message)
                        .lineLimit(2)
                        .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                WidgetMessageLine(text: empty.text) { icon }
            }
        }
    }

    private func titleLine(_ title: String, isPrivate: Bool) -> some View {
        Label {
            Text(verbatim: title).privacySensitive(isPrivate)
        } icon: {
            icon
        }
        .font(WidgetBlockFont.title)
        .lineLimit(1)
    }

    @ViewBuilder
    private func readingLines(_ content: WidgetReadingContent, valueFont: Font, showsDetail: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: WidgetMetrics.valueUnitSpacing) {
            Text(verbatim: content.value)
                .font(valueFont)
                .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                .widgetLayer(.primaryValue, in: surface)
                .privacySensitive()
            if !content.unit.isEmpty {
                Text(verbatim: content.unit)
                    .font(WidgetBlockFont.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    // Free text of the person, as private as the name.
                    .privacySensitive(content.isTitlePrivate)
            }
        }
        .lineLimit(1)
        if showsDetail {
            Text(verbatim: content.taken)
                .font(WidgetBlockFont.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

extension WidgetReadingBlock where Trailing == EmptyView {
    init(content: WidgetReadingContent?, empty: WidgetReadingEmpty, form: WidgetReadingForm, surface: WidgetSurface) {
        self.init(content: content, empty: empty, form: form, surface: surface) { EmptyView() }
    }

    init(content: WidgetReadingContent?, emptyText: String, form: WidgetReadingForm, surface: WidgetSurface) {
        self.init(content: content, empty: WidgetReadingEmpty(text: emptyText), form: form, surface: surface)
    }
}

/// A sentence where a value would stand: "No measurements yet", "All done".
private struct WidgetMessageLine<Icon: View>: View {
    let text: String
    @ViewBuilder let icon: Icon

    var body: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            icon
        }
        .font(WidgetBlockFont.message)
        .lineLimit(2)
        .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Dose

enum WidgetDoseForm {
    case corner, inline, rectangular
}

/// The next dose: its time first and large, then what to take.
struct WidgetDoseBlock<Action: View>: View {
    let content: WidgetDoseContent
    let form: WidgetDoseForm
    let surface: WidgetSurface
    /// Beside the lines of the rectangle: the round "Take" button. An element
    /// of its own for VoiceOver.
    @ViewBuilder var action: Action

    var body: some View {
        switch form {
        case .corner: corner.widgetSpoken(content.spoken)
        case .inline: inline.widgetSpoken(content.spoken)
        case .rectangular:
            HStack(spacing: WidgetMetrics.stackSpacing) {
                rectangular.widgetSpoken(content.spoken)
                action
            }
        }
    }

    private var icon: some View {
        Image(systemName: content.symbol)
            .widgetLayer(.statusSymbol, in: surface)
    }

    private var inline: some View {
        Label {
            Text(verbatim: content.inline)
        } icon: {
            icon
        }
        // One line cannot be hidden in part, so the name takes the time with it.
        .privacySensitive(content.name != nil)
    }

    @ViewBuilder
    private var corner: some View {
        #if os(watchOS)
            icon
                .font(.title2)
                .widgetLabel {
                    // The face draws this text along its bezel. Whether it
                    // hides it with private values is not proven, so the name
                    // is not there at all; VoiceOver has it.
                    Text(verbatim: content.corner)
                }
        #else
            icon
        #endif
    }

    @ViewBuilder
    private var rectangular: some View {
        switch content.headline {
        case let .time(time):
            WidgetLines { valueFont, showsDetail in
                HStack(alignment: .firstTextBaseline, spacing: WidgetMetrics.stackSpacing) {
                    icon.font(WidgetBlockFont.title)
                    Text(verbatim: time)
                        .font(valueFont)
                        .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                        .widgetLayer(.primaryValue, in: surface)
                }
                .lineLimit(1)
                doseLines(showsDetail: showsDetail)
            }
        case let .message(text):
            VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
                WidgetMessageLine(text: text) { icon }
                detailLine
            }
        }
    }

    @ViewBuilder
    private func doseLines(showsDetail: Bool) -> some View {
        if !showsDetail, content.oldState != nil {
            // The box has two lines: how old the state is goes before the dose.
            Text(verbatim: content.inline)
                .font(WidgetBlockFont.title)
                .lineLimit(1)
                .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
                .privacySensitive()
        } else if let name = content.name {
            // The dose stands whole or not at all: a cut "1…" could be read as
            // an amount.
            ViewThatFits(in: .horizontal) {
                if let dose = content.dose { Text(verbatim: "\(name) \(dose)") }
                Text(verbatim: name)
            }
            .font(WidgetBlockFont.title)
            .lineLimit(1)
            .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
            .privacySensitive()
        }
        if showsDetail { detailLine }
    }

    @ViewBuilder
    private var detailLine: some View {
        if let detail = content.detail {
            Text(verbatim: detail)
                .font(WidgetBlockFont.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
                .privacySensitive()
        }
    }
}

extension WidgetDoseBlock where Action == EmptyView {
    init(content: WidgetDoseContent, form: WidgetDoseForm, surface: WidgetSurface) {
        self.init(content: content, form: form, surface: surface) { EmptyView() }
    }
}

/// The face of the round "Take" button: an empty circle to tick off, as in
/// every list of things to do. A check mark only stands in it between the
/// first tap and the one that confirms, while the line says so.
struct WidgetTakeGlyph: View {
    let isArmed: Bool
    let surface: WidgetSurface

    var body: some View {
        Image(systemName: isArmed ? "checkmark.circle" : "circle")
            .resizable()
            .scaledToFit()
            .fontWeight(.light)
            .frame(width: WidgetMetrics.accessoryActionSide, height: WidgetMetrics.accessoryActionSide)
            .foregroundStyle(LAColor.accent)
            .widgetLayer(.actionButton, in: surface)
            .frame(width: WidgetMetrics.minTapTarget, height: WidgetMetrics.minTapTarget)
            .contentShape(Rectangle())
    }
}

// MARK: - Ring

/// The small ring, filled as far as its value like the rings in the app. Its
/// arc carries the band's colour; where the system drops colours the band's
/// shape stands beside the ring's own symbol.
struct WidgetSmallRing: View {
    enum Form {
        case circular, corner
        /// One of several beside each other: the ring takes the room of its
        /// cell, where a gauge keeps the size of a whole widget.
        case cell
    }

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.redactionReasons) private var redaction
    let content: WidgetRingContent
    var form: Form = .circular
    let surface: WidgetSurface

    /// Private values hidden: no arc and no band either.
    private var drawn: WidgetRingContent {
        redaction.contains(.privacy) ? content.hidden : content
    }

    private var tint: Color {
        drawn.tone.map(HLScoreBandPalette.arc(for:)) ?? LAColor.accent
    }

    var body: some View {
        switch form {
        case .circular: circular.widgetSpoken(content.spoken)
        case .corner: corner.widgetSpoken(content.spoken)
        case .cell: cell.widgetSpoken(content.spoken)
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let note = drawn.note {
            Text(verbatim: note)
                .lineLimit(1)
                .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
        } else {
            HStack(spacing: 1) {
                Image(systemName: drawn.symbol)
                if let bandMark { Image(systemName: bandMark) }
            }
            .widgetLayer(.statusSymbol, in: surface)
        }
    }

    private var bandMark: String? {
        drawn.bandMark(tint: WidgetTint(renderingMode))
    }

    private var value: some View {
        Text(verbatim: drawn.value)
            .lineLimit(1)
            .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
            .widgetLayer(.primaryValue, in: surface)
            .privacySensitive()
    }

    @ViewBuilder
    private var circular: some View {
        #if os(watchOS)
            // The gauge leaves its label half its height. On the smallest face
            // that shrinks the number to 8 points, so symbol and number take
            // the room inside the ring themselves.
            Gauge(value: drawn.fraction) { EmptyView() }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(tint)
                .overlay {
                    GeometryReader { proxy in
                        centre(diameter: min(proxy.size.width, proxy.size.height))
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
        #else
            Gauge(value: drawn.fraction) {
                icon
            } currentValueLabel: {
                if drawn.value.isEmpty {
                    icon.font(WidgetBlockFont.circleValue)
                } else {
                    VStack(spacing: 0) {
                        icon.font(.caption2)
                        value.font(WidgetBlockFont.circleValue)
                    }
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tint)
        #endif
    }

    private var cell: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width, proxy.size.height)
            WidgetRingCircle(
                fraction: drawn.fraction, colour: tint, track: tint.opacity(WidgetTintPolicy.tintedTrackOpacity),
                stroke: diameter * WidgetMetrics.cellRingShare, surface: surface
            )
            .overlay { centre(diameter: diameter) }
            .frame(width: diameter, height: diameter)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    /// Symbol over number in the largest box that stays clear of the ring.
    private func centre(diameter: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                if drawn.note.map(WidgetRingContent.leavesRoomForSymbol) ?? true {
                    // Beside a day or a band it steps back a little more.
                    centreSymbol(drawn.symbol, in: diameter, share: drawn.note == nil && bandMark == nil ? 1 : 0.6)
                }
                if let bandMark { centreSymbol(bandMark, in: diameter, share: 0.6) }
                if let note = drawn.note {
                    Text(verbatim: note)
                        .font(WidgetBlockFont.detail)
                        .lineLimit(1)
                        .minimumScaleFactor(WidgetMetrics.valueMinimumScale)
                }
            }
            .frame(height: diameter * (drawn.value.isEmpty ? WidgetMetrics.circleLoneSymbolShare : WidgetMetrics.circleSymbolShare))
            if !drawn.value.isEmpty { value.font(WidgetBlockFont.circleValue) }
        }
        .frame(width: diameter * WidgetMetrics.circleContentShare, height: diameter * WidgetMetrics.circleContentShare)
    }

    /// A wide symbol (a battery) weighs no more than a heart.
    private func centreSymbol(_ name: String, in diameter: CGFloat, share: CGFloat) -> some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: diameter * WidgetMetrics.circleSymbolWidth * share)
            .widgetLayer(.statusSymbol, in: surface)
    }

    /// The number with the ring's symbol before it, and the band's shape under
    /// that where its colour is gone. The bezel has the arc.
    private var corner: some View {
        HStack(spacing: WidgetMetrics.valueUnitSpacing) {
            VStack(spacing: 0) {
                Image(systemName: drawn.symbol)
                if let bandMark { Image(systemName: bandMark) }
            }
            .font(WidgetBlockFont.detail)
            .widgetLayer(.statusSymbol, in: surface)
            value.font(.title2)
        }
        #if os(watchOS)
        .widgetLabel {
            // The bezel holds one line: the arc, or the day of an old score.
            if let note = drawn.note {
                Text(verbatim: note)
            } else {
                Gauge(value: drawn.fraction) {
                    Text(verbatim: "")
                }
                .tint(tint)
                .widgetLayer(.ringProgress, in: surface)
            }
        }
        #endif
    }
}

// MARK: - Backdrop

/// The quiet ground of a card in the Smart Stack, one shade per subject. Watch
/// faces and the Lock Screen draw none of it. The shades stay clear of the
/// green, amber and red that mean a band.
struct WidgetBackdrop: View {
    let surface: WidgetSurface

    private var token: HLScoreBandPalette.Token {
        switch surface {
        case .nextDose, .compliance, .watchNextDose: .init(light: 0xE9EDF5, dark: 0x1C2536)
        case .healthScore, .overview, .watchHealthScore: .init(light: 0xEFEBF5, dark: 0x272038)
        case .latestMeasurement, .mood, .watchLatestMeasurement: .init(light: 0xE6EFF1, dark: 0x162B31)
        }
    }

    var body: some View {
        token.color
    }
}
