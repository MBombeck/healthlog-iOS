import Charts
import SwiftUI

/// Drug-level chart section for `MedicationDetailScreen`.
///
/// **MDR boundary (`14-coach-mental-model.md` + GROUND RULE 15):**
///
/// - Y-axis is **unit-less**. No tick labels. Caption reads "Geschätzter
///   Spiegel (relativ)" / "Estimated level (relative)".
/// - X-axis is dated.
/// - NO "predicted next peak" marker. NO clinical interpretation.
/// - Current-time vertical rule + last-dose dot are the ONLY annotations.
/// - Disclaimer copy below the chart is byte-equal to the server's locked
///   wording (`Localizable.xcstrings`).
///
/// **The gate is gone; the curve is not.** The server retired
/// Research Mode on 2026-08-08 (`0160052289e4`): *"The chart stopped consulting
/// the flag several releases ago and has painted for every account since… The
/// curve is simply part of the medication page now."* The opt-in, the
/// acknowledgment dialog, `/api/auth/me/research-mode` and the three user
/// columns went with it, so this section renders on its own inputs alone:
///
/// - doses available → `Chart` + the MDR caption in the chart card,
/// - no doses → no section.
///
/// There is no failure branch: with nothing to fetch there is nothing whose
/// failure could paint over the chart. The type name is kept — the section is
/// still MDR-bounded, and the name is what the UI census and the screen's call
/// site already address.
///
/// **There IS a third branch now, and it is a loading branch.**
/// The 12-10 "no skeleton zoo" decision is amended, not overturned: it was made
/// about a section whose input was assumed to be present, and the input is
/// `intakes`, which arrives as a first page plus up to 80 sequential drain
/// pages. The section was therefore handed one partial dose set per page, drew
/// each as if it were the finished curve, and then jumped when the last one
/// landed — the operator's A3. One loading branch with the chart's own reserved
/// height, keyed off the store's settled-collection fact rather than off a
/// timer, is a statement about a section whose input is known to arrive late.
///
/// The curve is no longer computed here either: ``MedicationDetailStore``
/// publishes a settled ``MedicationDetailStore/DrugLevelCurve`` computed once
/// per settled input, off the render path.
struct MDRGatedDrugLevelSection: View {
    @Bindable var store: MedicationDetailStore
    let drug: GLP1DrugCatalog.DrugRecord

    var body: some View {
        // Without a logged dose there is no curve and nothing to do
        // here (logging happens on the card), so the section is absent rather
        // than a card saying so. The label carries "(relative)", the unit-less
        // framing the caption above the chart used to state on its own line.
        if store.drugLevelSection != .empty {
            Group {
                HLSectionHeader("Estimated drug level", rank: .area)
                switch store.drugLevelSection {
                case .loading, .empty:
                    DrugLevelLoadingPlaceholder()
                case let .curve(curve):
                    DrugLevelChartView(drug: drug, curve: curve)
                }
            }
        }
    }
}

// MARK: - Loading

/// The reserved frame the curve will fill. Same caption line and same ghost
/// card as the chart, and the height comes from `HLChartStyle.height(.side)` —
/// the chart's own height rule — so nothing moves when the curve arrives and
/// Phase 17's consistency sweep has no hardcoded point value to chase.
private struct DrugLevelLoadingPlaceholder: View {
    var body: some View {
        HLCard {
            HLInlineProgress()
                .frame(maxWidth: .infinity)
                .frame(height: HLChartStyle.height(.side))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Loading")))
    }
}

// MARK: - Disclaimer caption

/// 1.0.3 (App Review 1.4.1) — the disclaimer names EMA population PK, so the
/// citation belongs directly beneath it: the sheet resolves the drug's own EMA
/// EPAR (and, for tirzepatide, the Schneck & Urva DOI) from `drugID`. 1.4 B2:
/// both sit at the chart card's foot instead of under the card.
private struct DisclaimerCaption: View {
    let drugID: GLP1DrugCatalog.DrugID

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xxs) {
            Text(String(localized: "Educational estimate from EMA-published population pharmacokinetics. Not a measurement."))
                .hlText(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            HLSourcesLink(topic: .glp1Pharmacokinetics(drugID))
        }
    }
}

// MARK: - Chart

/// The actual PK chart. **DO NOT** add y-axis tick labels, predictive markers,
/// or any clinical interpretation overlay here. Future maintainers: a
/// "predicted next peak" marker breaches GROUND RULE 15 — the lint rule in
/// `Pharmacokinetics/.swiftlint.yml` will flag the obvious cases but cannot
/// catch every formulation. Trust the regulatory ceiling.
private struct DrugLevelChartView: View {
    let drug: GLP1DrugCatalog.DrugRecord
    /// The settled curve, computed once by the store. The window
    /// (21 d back, no projection, 6 h step — web parity, 2026-07-18) moved to
    /// `MedicationDetailStore.drugLevelChartOptions` together with the
    /// computation it parameterizes. Nothing in this view computes a curve, and
    /// nothing here may start doing so again: `body` runs on every unrelated
    /// store mutation, and this input settles exactly once.
    let curve: MedicationDetailStore.DrugLevelCurve

    private var doses: [Glp1PK.DoseEvent] {
        curve.doses
    }

    private var samples: [Glp1PK.Sample] {
        curve.samples
    }

    /// Reference "now" the curve is anchored to, captured by the store when it
    /// computed the curve — so the two can never disagree.
    private var asOf: Date {
        curve.asOf
    }

    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                Chart {
                    ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                        // Only the line: no fill under the curve (Z15).
                        LineMark(
                            x: .value("Date", date(for: sample.tHours)),
                            y: .value("medication.drugLevel.chart.level", sample.concentration)
                        )
                        .foregroundStyle(HLText.primary)
                        .lineStyle(StrokeStyle(lineWidth: HLChartStyle.lineWidth))
                        .interpolationMethod(HLChartStyle.seriesInterpolation)
                    }
                    ForEach(Array(doses.enumerated()), id: \.offset) { _, dose in
                        PointMark(
                            x: .value("Date", dose.takenAt),
                            y: .value("medication.drugLevel.chart.level", 0)
                        )
                        .symbol(.circle)
                        .symbolSize(HLChartStyle.latestPointSymbolSize)
                        .foregroundStyle(HLText.primary)
                        .annotation(position: .bottom, alignment: .center) {
                            Image(systemName: "syringe.fill")
                                .font(.hlCaption2)
                                .foregroundStyle(HLText.primary)
                        }
                    }
                    RuleMark(x: .value("Now", asOf))
                        .foregroundStyle(HLText.tertiary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: HLChartGrid.thresholdWidth, dash: HLChartGrid.thresholdDash))
                        // Kept inside the plot: above it the label sat on
                        // the card's top edge and was cut.
                        .annotation(
                            position: .top,
                            alignment: .leading,
                            overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                        ) {
                            Text(String(localized: "Now"))
                                .hlText(.footnote)
                                .padding(.horizontal, HLSpace.xs)
                        }
                }
                // MDR boundary — Y-axis MUST stay unit-less. Do not add
                // AxisMarks(values:) or any tick labels here. The
                // `.chartYAxis(.hidden)` is the locked render rule. The
                // SwiftLint custom rule in `Pharmacokinetics/.swiftlint.yml`
                // tries to catch obvious regressions; trust the boundary.
                .chartYAxis(.hidden)
                // The app's one date-axis rule.
                .chartXAxis { ChartDateAxis.marks(for: samples.map { date(for: $0.tHours) } + [asOf]) }
                .frame(height: HLChartStyle.height(.side))
                .accessibilityChartDescriptor(
                    HLChartDescriptor(Self.buildDescriptor(drug: drug, curve: curve))
                )
                DisclaimerCaption(drugID: drug.id)
            }
        }
    }

    /// Build an `AXChartDescriptor` whose Y-axis returns **qualitative**
    /// strings only — never a numeric concentration. Anchors to the per-
    /// sample shot-phase (rising / peak / fading) so VoiceOver reads
    /// "Rising at March 7th, 14:00" instead of "0.32 at March 7th".
    ///
    /// The phase classification is no longer computed here.
    /// `Glp1PK.shotPhase` runs a whole probe curve per sample, so this loop was
    /// O(samples × doses × probe) on every body pass of a section whose input
    /// settles exactly once. The store computes the phases with the curve; this
    /// is now pure assembly plus the localization of a closed-set enum.
    private static func buildDescriptor(
        drug: GLP1DrugCatalog.DrugRecord,
        curve: MedicationDetailStore.DrugLevelCurve
    ) -> AXChartDescriptor {
        let samples = curve.samples
        let asOf = curve.asOf
        let title = String(localized: "Estimated drug level — \(drug.inn)")
        let summary = String(localized: "Qualitative trend. Y axis without unit. Educational estimate.")

        // Index-keyed x label gives VoiceOver a readable date for
        // each sample.

        let points = samples.enumerated().map { idx, sample -> (x: Double, y: Double, xLabel: String) in
            let absoluteDate = asOf.addingTimeInterval(sample.tHours * 3600)
            return (
                x: Double(idx),
                y: sample.concentration,
                xLabel: HLDateFormat.dateTime(absoluteDate)
            )
        }

        // The per-sample phase classification, so VoiceOver reads a qualitative
        // label and never a numeric value. Computed once with the curve, in the
        // store; localized here.
        let phaseLabels: [String] = curve.phases.map(Self.phaseLabel)

        return HLChartAX.singleSeries(
            title: title,
            summary: summary,
            xAxisTitle: String(localized: "Date"),
            yAxisTitle: String(localized: "Estimated level (relative)"),
            seriesName: drug.inn,
            points: points,
            yValueLabel: { value in
                // Find the nearest sample index — its phase becomes the label.
                guard let nearest = samples.enumerated().min(
                    by: { abs($0.element.concentration - value) < abs($1.element.concentration - value) }
                ) else {
                    return String(localized: "undetermined")
                }
                return phaseLabels[nearest.offset]
            }
        )
    }

    private static func phaseLabel(_ phase: Glp1PK.ShotPhase) -> String {
        switch phase {
        case .rising: String(localized: "rising")
        case .peak: String(localized: "near peak")
        case .fading: String(localized: "fading")
        case .none: String(localized: "undetermined")
        }
    }

    private func date(for tHours: Double) -> Date {
        asOf.addingTimeInterval(tHours * 3600)
    }
}
