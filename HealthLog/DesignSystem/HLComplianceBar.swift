import SwiftUI

/// Shared medication-compliance bar primitive — **FW1-C.**
///
/// `ComplianceBand` (DesignSystem/ComplianceBand.swift) already unified the
/// *colour/threshold* contract across the three med surfaces. But the *bar
/// geometry* was still hand-rolled twice — `ActiveMedicationRow.ComplianceBar`
/// (med-card) and `InsightsMedicationsPage.InsightsComplianceBar` (Insights
/// medications page) each drew their own label row + capsule track + fill +
/// band-tick marks. They had already drifted apart: the card showed 40 %/70 %
/// colour-blind tick marks and an `HLText.tertiary.opacity(0.15)` empty track,
/// while the Insights copy dropped the ticks and used
/// `HLColor.backgroundEleva` for the empty track. Same data, two silhouettes.
///
/// This primitive owns the one canonical geometry so the two call-sites can
/// never drift again:
///
/// - **Label row:** a fact pair in the roles of ``HLFactRow`` (row title and
///   row value), so the bar reads as one more
///   fact row of the card it stands in, with its track underneath.
/// - **Track:** 6pt-tall capsule, `HLColor.backgroundEleva` empty tone
///   (the DRIFT-8 convergence token), `ComplianceBand`-coloured fill, animated
///   on `rate` at the shared 0.4 s tempo.
/// - **Band ticks:** 1pt hairlines at the 40 % + 70 % band boundaries
///   (`HLText.tertiary` @ 0.55), so a colour-blind user reads the band even
///   without the hue. Now shown on BOTH surfaces (was card-only).
/// - **Without a rate** the row is its own placeholder: label, value and
///   track in the skeleton's tone at the height of the finished row. The
///   ticks mark the bands of a rate, so they come with it.
public struct HLComplianceBar: View {
    private let label: String
    private let rate: Int?

    /// - Parameter rate: `nil` while the rate is still on its way.
    public init(label: String, rate: Int?) {
        self.label = label
        self.rate = rate
    }

    private var fillRatio: CGFloat {
        CGFloat(max(0, min(100, rate ?? 0))) / 100
    }

    private var fillColor: Color {
        ComplianceBand.band(forPercent: rate ?? 0).color
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// From the accessibility sizes on the rate stands under its label, as
    /// in ``HLFactRow``, so the label is never squeezed into syllables.
    public nonisolated static func stacks(at typeSize: DynamicTypeSize) -> Bool {
        typeSize.isAccessibilitySize
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            if Self.stacks(at: dynamicTypeSize) {
                VStack(alignment: .leading, spacing: HLSpace.xxs) {
                    labelText
                    rateText
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: HLSpace.sm) {
                    labelText
                    Spacer(minLength: HLSpace.sm)
                    rateText
                }
            }
            track
                .frame(height: 6)
        }
        .redacted(reason: rate == nil ? .placeholder : [])
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(spokenLabel))
    }

    private var spokenLabel: String {
        guard let rate else { return String(localized: "med.compliance.loading") }
        return String(format: String(localized: "med.card.compliance.a11y"), label, rate)
    }

    @ViewBuilder
    private var track: some View {
        if rate == nil {
            Capsule()
                .fill(HLSurface.tertiary)
        } else {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(HLColor.backgroundEleva)
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(0, proxy.size.width * fillRatio))
                        // Smooth the fill grow when `rate` shifts (e.g. operator
                        // taps Genommen and the 7-day rate climbs). Keyed on the
                        // rate Int so SwiftUI re-runs only on real changes.
                        // 0.4 s lines up with the ring-fill tempo.
                        .hlAnimation(.smooth(duration: 0.4), value: rate)
                    // Shape-encode the band boundaries (40 % + 70 %) as a pair of
                    // 1pt-wide × full-height ticks so a colour-blind user still
                    // sees where the warning / good band starts and ends.
                    bandTick(at: 0.40, width: proxy.size.width)
                    bandTick(at: 0.70, width: proxy.size.width)
                }
            }
        }
    }

    private var labelText: some View {
        Text(label)
            .hlText(HLFactRow.labelRole)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var rateText: some View {
        Text(HLNumberFormat.percent(rate ?? 100))
            .hlText(HLFactRow.valueRole)
    }

    private func bandTick(at fraction: CGFloat, width: CGFloat) -> some View {
        Rectangle()
            .fill(HLText.tertiary.opacity(0.55))
            .frame(width: 1)
            .offset(x: max(0, width * fraction))
    }
}

#Preview("HLComplianceBar") {
    VStack(spacing: HLSpace.lg) {
        HLComplianceBar(label: "7 days", rate: 92)
        HLComplianceBar(label: "30 days", rate: 58)
        HLComplianceBar(label: "90 days", rate: 31)
    }
    .padding(HLSpace.lg)
    .background(HLSurface.primary)
}
