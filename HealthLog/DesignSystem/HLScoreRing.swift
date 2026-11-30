import SwiftUI

/// **The ring of every 0 to 100 score.**
///
/// A `Canvas`-drawn, one-shot score gauge. Its colour always means the band
/// (``HLScoreRingTone``): good, fair or low in the shared scale of
/// ``HLScoreBandPalette``, the neutral ink for a score without a band, the
/// track alone with a dash in its centre for a score that is not about
/// today. A ring takes no colour from its caller, so no score can bring a
/// colour of its own: which score it is, the symbol and the name beside it
/// say (`ScoreRingRuleTests`).
///
/// The arc's length and the number say the value, the colour its band. No
/// band word is painted at a ring; ``HLScoreRingLockup`` speaks it in the
/// ring's label.
///
/// - **`arcDegrees`**: `360` (full ring) or less (open-bottom gauge).
/// - **`ticks`**: hairline radial marks at positions along the arc.
/// - **`segments`**: an optional fill in opacity steps of the arc's colour.
/// - **`compact`**: a row-sized variant without centre text.
///
/// One-shot `Canvas` render per value change, without a sweep: a `Canvas`
/// does not animate, and the sweep's rewind to 0 could stick.
public struct HLScoreRing: View {
    /// Fill fraction 0…1 (score ÷ scale). For a gauge this is the cap-dot
    /// position along the open arc; for a ring it is the trim end.
    private let fraction: Double
    /// The big centre value text (e.g. "84", "42.1"). `nil` / `compact` → no
    /// centre text.
    private let value: String?
    /// The small label under the value (a unit). `nil` → no label.
    private let label: String?
    /// Arc sweep in degrees: `360` = full ring, `<360` = open-bottom gauge
    /// (centred on top, gap at the bottom).
    private let arcDegrees: Double
    /// Band-boundary positions 0…1 drawn as hairline radial ticks. Decorative
    /// (VoiceOver-hidden) — the band is announced in the value text.
    private let ticks: [Double]
    /// What the ring shows: a band, the neutral ink, or the track alone.
    private let tone: HLScoreRingTone
    /// Optional opacity-banded segmented fill (sleep stages). Each entry is a
    /// fraction of the arc; rendered as adjacent arc wedges in the
    /// opacity ladder of the arc's colour. `nil` → single flat fill.
    private let segments: [Double]?
    /// Contributor-row variant: ~24 pt, no centre text, thinner stroke.
    private let compact: Bool
    /// VoiceOver label for the combined element (framed: "Readiness 84 of 100,
    /// good"). When `nil`, falls back to `value`.
    private let accessibilityLabelOverride: String?
    /// Centre-value font scales with Dynamic Type (mirrors `HLRing.fontRatio`),
    /// so the hero number grows with the Large setting instead of shrinking in
    /// the ring.
    @ScaledMetric(relativeTo: .title) private var fontRatio: CGFloat = 0.22
    /// The compact value role at the reader's text size (17 pt at Large):
    /// the least the centre value is set in, so it never reads smaller than
    /// the label under the ring.
    @ScaledMetric(relativeTo: .body) private var compactValueSize: CGFloat = 17

    /// The centre value's size: it grows with the ring, but never below the
    /// compact value role. Pure, so the floor is tested without a host.
    nonisolated static func centreValueSize(side: CGFloat, scaledRatio: CGFloat, compactSize: CGFloat) -> CGFloat {
        max(compactSize, side * scaledRatio)
    }

    /// Centre-value scale floor. A 2-digit number sits at full size; the floor
    /// only engages for the widest 3-digit centre value ("100") so it fits on
    /// one line inside the ring. ~0.6 is enough to fit "100" where "84" sat,
    /// without over-shrinking smaller numbers.
    nonisolated static let centreValueScaleFloor: CGFloat = 0.6

    public init(
        fraction: Double,
        value: String? = nil,
        label: String? = nil,
        arcDegrees: Double = 360,
        ticks: [Double] = [],
        tone: HLScoreRingTone = .neutral,
        segments: [Double]? = nil,
        compact: Bool = false,
        accessibilityLabel: String? = nil
    ) {
        // A ring without a score about today draws its track and the dash,
        // whatever it is handed: no arc, no number, no unit.
        let clamped = tone.showsTrackOnly ? 0 : max(0, min(1, fraction))
        self.fraction = clamped
        self.value = tone.showsTrackOnly ? HLScoreRingTone.trackOnlyMark : value
        self.label = tone.showsTrackOnly ? nil : label
        self.arcDegrees = max(1, min(360, arcDegrees))
        self.ticks = ticks
        self.tone = tone
        self.segments = segments
        self.compact = compact
        accessibilityLabelOverride = accessibilityLabel
    }

    public var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let stroke = compact
                ? max(2.5, side * HLRing.strokeRatio)
                : HLRing.derivedStroke(forSide: side)
            ZStack {
                Canvas { ctx, size in
                    Self.draw(
                        in: ctx,
                        size: size,
                        stroke: stroke,
                        // The arc is the score itself, at every paint. An
                        // appear sweep wrote 0 and then, animated, the score;
                        // the `Canvas` drew the 0 and was not drawn again for
                        // the animated write, so a ring that joined a standing
                        // row (readiness after the morning read) kept a bare
                        // track (store pictures of 30 Nov 2026, iPad).
                        fraction: fraction,
                        arcDegrees: arcDegrees,
                        ticks: ticks,
                        segments: segments,
                        trackColor: HLScoreBandPalette.track.color,
                        fillColor: HLScoreBandPalette.arc(for: tone)
                    )
                }
                if !compact {
                    centreLabel(side: side)
                }
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityLabelOverride ?? (tone.showsTrackOnly ? nil : value) ?? ""))
        .accessibilityValue(Text(accessibilityValueText))
    }

    /// The default VoiceOver value: the centre value with the word under it
    /// (the `label`), so the ring announces "84, ready" instead of "84, 84". Callers that
    /// pass an explicit `accessibilityLabel:` keep their own label; this value
    /// rides alongside it. Falls back to the percentage when there is no value.
    private var accessibilityValueText: String {
        // The dash is a mark for the eye; the spoken label says what is missing.
        guard !tone.showsTrackOnly else { return "" }
        return Self.composedAccessibilityValue(value: value, label: label, fraction: fraction)
    }

    /// Pure composition of the default VoiceOver value (`value`, `label`),
    /// hoisted `nonisolated static` so the announcement is
    /// unit-testable without a SwiftUI host. Falls back to the percentage when
    /// nothing else is present.
    nonisolated static func composedAccessibilityValue(
        value: String?,
        label: String?,
        fraction: Double
    ) -> String {
        var parts: [String] = []
        if let value, !value.isEmpty {
            parts.append(value)
        }
        if let label, !label.isEmpty {
            parts.append(label)
        }
        if parts.isEmpty {
            // Catalog key `%lld percent` (EN + DE), rounded — no-value fallback.
            let percent = HLNumberFormat.percentValue(ofFraction: fraction)
            return String(localized: "\(percent) percent", comment: "Ring a11y value fallback, e.g. \"60 percent\"")
        }
        return parts.joined(separator: ", ")
    }

    private func centreLabel(side: CGFloat) -> some View {
        VStack(spacing: HLSpace.xxs) {
            if let value {
                Text(value)
                    .font(.hlMetric(Self.centreValueSize(side: side, scaledRatio: fontRatio, compactSize: compactValueSize)))
                    .foregroundStyle(HLText.primary)
                    .monospacedDigit()
                    // A 3-digit score ("100") otherwise wraps to two lines inside
                    // the ring; pin a single line and let it tighten + scale down
                    // only as far as the floor needs (≈0.6 ⇒ "100" fits at every
                    // 0–100 score, while 2-digit numbers never shrink).
                    .lineLimit(1)
                    .minimumScaleFactor(Self.centreValueScaleFloor)
                    .allowsTightening(true)
                    .truncationMode(.middle)
                    .contentTransition(.numericText())
                    .hlAnimation(.snappy(duration: 0.25), value: value)
            }
            if let label {
                HLScoreRingCaption(label: label, color: HLText.secondary)
            }
        }
        // Keep the centre stack clear of the stroke + gauge gap.
        .padding(.horizontal, side * 0.18)
    }

    // MARK: - Canvas drawing (pure, one-shot)

    /// Draws track, fill (single or segmented) and boundary ticks in one pass. `nonisolated static` + pure args so the
    /// geometry is unit-testable without a SwiftUI host .
    ///
    /// Angle convention: 0° is the top (12 o'clock), sweeping clockwise. A
    /// `360°` arc is a full ring starting at top; a `<360°` arc is centred on
    /// top with the gap split evenly at the bottom (open-bottom gauge).
    nonisolated static func draw(
        in ctx: GraphicsContext,
        size: CGSize,
        stroke: CGFloat,
        fraction: Double,
        arcDegrees: Double,
        ticks: [Double],
        segments: [Double]?,
        trackColor: Color,
        fillColor: Color
    ) {
        let side = min(size.width, size.height)
        let radius = (side - stroke) / 2
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let sweep = min(360, max(1, arcDegrees))
        // Start at top, centred. Full ring → start at top (−90° in standard
        // math frame). Gauge → rotate the start back by half the missing arc.
        let gap = 360 - sweep
        // Full ring → start at top (−90° in the standard math frame). Gauge →
        // rotate the start back by half the missing arc so the gap is centred
        // at the bottom.
        let startDeg = -90 + gap / 2
        let startAngle = Angle.degrees(startDeg)
        let endAngle = Angle.degrees(startDeg + sweep)

        func point(at t: Double) -> CGPoint {
            let deg = startDeg + sweep * max(0, min(1, t))
            let rad = deg * .pi / 180
            return CGPoint(x: centre.x + radius * cos(rad), y: centre.y + radius * sin(rad))
        }

        // 1. Track — recessed hairline channel (the groove).
        var track = Path()
        track.addArc(center: centre, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        ctx.stroke(track, with: .color(trackColor), style: StrokeStyle(lineWidth: stroke, lineCap: .round))

        // 2. Fill — single flat accent, OR an opacity-banded segmented bar
        //    (sleep stages). Segments differ by the opacity
        //    ladder, never by hue.
        if let segments, !segments.isEmpty {
            let total = max(0.0001, segments.reduce(0, +))
            let opacitySteps: [Double] = [1.0, 0.7, 0.45, 0.18]
            var cursor = 0.0
            for (index, raw) in segments.enumerated() {
                let frac = raw / total
                let segStart = cursor
                let segEnd = cursor + frac * fraction
                cursor += frac * fraction
                guard segEnd > segStart else { continue }
                var seg = Path()
                seg.addArc(
                    center: centre,
                    radius: radius,
                    startAngle: .degrees(startDeg + sweep * segStart),
                    endAngle: .degrees(startDeg + sweep * segEnd),
                    clockwise: false
                )
                let op = opacitySteps[min(index, opacitySteps.count - 1)]
                ctx.stroke(
                    seg,
                    with: .color(fillColor.opacity(op)),
                    style: StrokeStyle(lineWidth: stroke, lineCap: .butt)
                )
            }
        } else if fraction > 0 {
            var fill = Path()
            fill.addArc(
                center: centre,
                radius: radius,
                startAngle: startAngle,
                endAngle: .degrees(startDeg + sweep * fraction),
                clockwise: false
            )
            ctx.stroke(fill, with: .color(fillColor), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
        }

        // 3. Boundary ticks — hairline radial marks at band cutoffs, the arc's colour
        //    @ 0.40 so they read above the 0.10 track without competing with the
        //    fill. Drawn from just inside to just outside the stroke channel.
        let tickColor = fillColor.opacity(0.40)
        let tickWidth = max(1, stroke * 0.18)
        for t in ticks where t > 0 && t < 1 {
            let deg = startDeg + sweep * t
            let rad = deg * .pi / 180
            let inner = radius - stroke * 0.55
            let outer = radius + stroke * 0.55
            var tick = Path()
            tick.move(to: CGPoint(x: centre.x + inner * cos(rad), y: centre.y + inner * sin(rad)))
            tick.addLine(to: CGPoint(x: centre.x + outer * cos(rad), y: centre.y + outer * sin(rad)))
            ctx.stroke(tick, with: .color(tickColor), style: StrokeStyle(lineWidth: tickWidth, lineCap: .butt))
        }
    }
}

/// The small word under a ring's value.
///
/// The ring keeps its size at every text size, and so does the word in its
/// centre, like the value above it: it cannot wrap and must not be
/// hyphenated. It stays on one line, keeps the size it has at the standard
/// text size (``largestTypeSize``) and shrinks down to ``minimumScale`` when
/// it is wider than the ring's centre. A larger word would leave a long one
/// cut off and push a short one onto the stroke; the ring's spoken label
/// carries the word at every size.
struct HLScoreRingCaption: View {
    /// Where the word stops growing with the text size.
    static let largestTypeSize: DynamicTypeSize = .large
    /// How far the word may shrink, the floor of the caption in ``HLRing``.
    nonisolated static let minimumScale: CGFloat = HLRing.labelMinimumScale

    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .font(.hlCaption)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(Self.minimumScale)
            .allowsTightening(true)
            .dynamicTypeSize(...Self.largestTypeSize)
    }
}

#Preview("HLScoreRing — ring / gauge / sleep / compact") {
    ScrollView {
        VStack(spacing: HLSpace.xxl) {
            HStack(spacing: HLSpace.lg) {
                HLScoreRing(
                    fraction: 0.84,
                    value: "84",
                    label: "Bereit",
                    tone: .band(.good)
                )
                .frame(width: 140, height: 140)

                HLScoreRing(
                    fraction: 0.32,
                    value: "32",
                    label: "Niedrig",
                    tone: .band(.low)
                )
                .frame(width: 140, height: 140)
            }
            // Open-bottom gauge — Cardio-Fitness / VO₂max spectrum position.
            HLScoreRing(
                fraction: 0.62,
                value: "42.1",
                label: "ml/kg/min",
                arcDegrees: 220,
                ticks: [0.33, 0.66]
            )
            .frame(width: 160, height: 160)

            // Segmented sleep-stage bar (opacity ladder, no hue).
            HLScoreRing(
                fraction: 1.0,
                value: "78",
                label: "Schlaf",
                tone: .band(.fair),
                segments: [0.55, 0.20, 0.18, 0.07]
            )
            .frame(width: 140, height: 140)

            // Compact contributor-row dots.
            HStack(spacing: HLSpace.lg) {
                ForEach([0.9, 0.6, 0.3], id: \.self) { f in
                    HLScoreRing(fraction: f, compact: true)
                        .frame(width: 24, height: 24)
                }
            }
        }
        .padding(HLSpace.xl)
        .frame(maxWidth: .infinity)
    }
    .background(HLSurface.primary)
}
