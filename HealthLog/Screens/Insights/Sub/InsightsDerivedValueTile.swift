import SwiftUI

// **The derived ages as metric tiles** (#334, plan 2.3). Cardio fitness,
// vascular age and HRV balance were a second family of ring cards beside the
// score rings, although none of them is a 0 to 100 score. They are values,
// so they stand in the anatomy of every metric tile: the symbol and the name
// in the head, the value and its unit under it. One tile family for one
// role, and no ring that adds to the three.

/// What a derived value tile shows, worked out without a view.
struct InsightsDerivedValueTileModel: Equatable, Identifiable {
    /// The derived metric id (`FITNESS_AGE`, `VASCULAR_AGE_DELTA`, `HRV_BALANCE`).
    let id: String
    /// The head's symbol: the measurement the value comes from.
    let symbol: String
    let title: String
    /// The whole number of years, or the server's band word.
    let value: String
    /// The unit under the value ("yr younger", "yr above"); `nil` for a band.
    let unit: String?
    /// The whole statement for VoiceOver, the server's re-frame sentence.
    let spokenLabel: String

    /// The tile for `dto`, or `nil` where it has nothing honest to show: no
    /// fitness delta, no vascular value, no HRV band.
    nonisolated static func make(_ dto: DerivedMetricDTO) -> Self? {
        let title = InsightsDerivedCopy.title(for: dto.metric)
        switch dto.metric {
        case InsightsScoreCardsBlock.gaugeID:
            guard dto.value != nil else { return nil }
            let years = dto.value?.fitnessAgeDeltaYears
            return Self(
                id: dto.metric,
                symbol: MetricKindDescriptor.descriptor(for: .vo2Max).sfSymbol,
                title: title,
                value: wholeYears(years),
                unit: fitnessUnit(years),
                spokenLabel: "\(title), \(InsightsDerivedCopy.fitnessHeadline(years))"
            )
        case InsightsScoreCardsBlock.vascularID:
            guard InsightsScoreCardsBlock.isRenderableScore(dto) else { return nil }
            let years = dto.value?.deltaYears
            return Self(
                id: dto.metric,
                symbol: MetricKindDescriptor.descriptor(for: .vascularAge).sfSymbol,
                title: title,
                value: wholeYears(years),
                unit: vascularUnit(years),
                spokenLabel: "\(title), \(InsightsDerivedCopy.vascularHeadline(years))"
            )
        case InsightsScoreCardsBlock.hrvBalanceID:
            guard InsightsScoreCardsBlock.isRenderableScore(dto),
                  let band = WellnessScorePresentation.hrvBalanceValueText(dto) else { return nil }
            let headline = InsightsDerivedCopy.hrvHeadline(dto.value?.band) ?? band
            return Self(
                id: dto.metric,
                symbol: MetricKindDescriptor.descriptor(for: .hrv).sfSymbol,
                title: title,
                value: band,
                unit: nil,
                spokenLabel: "\(title), \(headline)"
            )
        default:
            return nil
        }
    }

    /// The whole-number size of a years delta ("3"), "0" without one.
    nonisolated static func wholeYears(_ years: Double?) -> String {
        guard let years, years.rounded() != 0, let magnitude = Int(safeServer: abs(years)) else { return "0" }
        return "\(magnitude)"
    }

    /// "yr younger", "yr older" or "yr on par" for a fitness-age delta.
    nonisolated static func fitnessUnit(_ years: Double?) -> String {
        guard let years, years.rounded() != 0 else { return String(localized: "yr on par") }
        return years < 0 ? String(localized: "yr younger") : String(localized: "yr older")
    }

    /// "yr below", "yr above" or "yr in line" for a vascular-age delta.
    nonisolated static func vascularUnit(_ years: Double?) -> String {
        guard let years, years.rounded() != 0 else { return String(localized: "yr in line") }
        return years < 0 ? String(localized: "yr below") : String(localized: "yr above")
    }
}

/// One derived value in the metric tile's anatomy, the whole of it a button
/// that opens the value's detail.
struct InsightsDerivedValueTile: View {
    let model: InsightsDerivedValueTileModel
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    HLTileHeaderRow(icon: model.symbol, title: Text(verbatim: model.title)) {
                        EmptyView()
                    }
                    // The unit small under the value, as in the row of
                    // metric tiles on Today, so values of a row share one
                    // baseline whatever their width.
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: model.value)
                            .hlText(.tileValue)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        if let unit = model.unit {
                            Text(verbatim: unit)
                                .hlText(.valueUnit)
                                .lineLimit(1)
                        }
                    }
                }
                // Fills the height its grid row offers, so the tiles of a
                // row stand equally tall.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .hlPressable(hover: .lift) // Press feedback, the card rises under the pointer
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: model.spokenLabel))
        .accessibilityHint(Text(String(localized: "Double-tap for the breakdown")))
        .accessibilityIdentifier("insights.scoreCard.\(model.id)")
    }
}
