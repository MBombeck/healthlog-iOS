import SwiftUI

/// Shape-aware placeholder for the cold-launch Insights tab. Mirrors the
/// live composition rhythm — HealthScore hero, two insight cards, an
/// observation card with a chart well, and a recommendation row. Renders
/// only while `InsightsScreen.isShowingInitialSkeleton` is true (digest
/// missing, cards empty, trend-input measurements empty AND a fetch is
/// in-flight); a single non-empty source flips the gate back to the
/// live composition.
///
/// Lives in its own file so `InsightsScreen.swift` stays under the
/// 600-line SwiftLint `file_length` baseline once the W-IMPL-SKELETON
/// skeleton-vs-live gate splits the body into two computed branches.
struct InsightsSkeletonContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            // HealthScore hero — 92pt ring + score/caption capsules.
            HLCard {
                HStack(spacing: HLLayout.cardGap) {
                    HLSkeleton(.circle, width: 92, height: 92)
                    VStack(alignment: .leading, spacing: HLSpace.sm) {
                        HLSkeleton(.capsule, width: 140, height: 14)
                        HLSkeleton(.capsule, width: 100, height: 28)
                        HLSkeleton(.capsule, width: 180, height: 12)
                    }
                    Spacer(minLength: 0)
                }
            }

            // The columns of the page that comes (``HLPageFlow``).
            HLPageFlow { cards }
        }
    }

    @ViewBuilder
    private var cards: some View {
        // BMI / BP-style insight cards — title row + value strip.
        ForEach(0 ..< 2, id: \.self) { _ in
            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    HLSkeleton(.capsule, width: 120, height: 16)
                    HStack(spacing: HLSpace.md) {
                        HLSkeleton(.capsule, width: 80, height: 28)
                        HLSkeleton(.capsule, width: 100, height: 12)
                        Spacer(minLength: 0)
                    }
                    HLSkeleton(.capsule, width: 220, height: 12)
                }
            }
            .hlPageColumn(.trailing)
        }

        // Trend observation / chart card silhouette — title + tall
        // rectangle well + small caption.
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                HLSkeleton(.capsule, width: 160, height: 16)
                HLSkeleton(.rect, height: HLChartStyle.heightCompact, cornerRadius: 12)
                HLSkeleton(.capsule, width: 200, height: 12)
            }
        }
        .hlPageColumn(.leading)

        // Recommendation row — sparkles icon + body capsules.
        HLCard {
            HStack(spacing: HLSpace.md) {
                HLSkeleton(.circle, width: 24, height: 24)
                VStack(alignment: .leading, spacing: HLSpace.xs) {
                    HLSkeleton(.capsule, width: 200, height: 14)
                    HLSkeleton(.capsule, width: 140, height: 12)
                }
                Spacer(minLength: 0)
            }
        }
        .hlPageColumn(.leading)
    }
}

/// The score tiles while the server still computes them: three tiles in
/// the row's shape, a ring and a label each. VoiceOver hears the one sentence
/// the loose caption used to show.
struct InsightsScoreCardsSkeleton: View {
    var body: some View {
        HStack(spacing: InsightsScoreRowLayout.gap) {
            ForEach(0 ..< 3, id: \.self) { _ in
                HLCard {
                    VStack(spacing: HLSpace.sm) {
                        HLSkeleton(.circle, width: InsightsScoreTile.ringDiameter, height: InsightsScoreTile.ringDiameter)
                        HLSkeleton(.capsule, width: 56, height: 12)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, HLSpace.xs)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("insights.overview.derived.preparing"))
        .accessibilityIdentifier("insights.overview.derived.preparing")
    }
}
