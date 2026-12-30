import SwiftUI

// The score tiles of the Insights overview: the compact tile of the score
// row (every 0 to 100 score, and the cycle). The derived values further down
// (cardio fitness, vascular age, HRV balance) are metric tiles
// (`InsightsDerivedValueTile`, #334).

// MARK: - The compact tile of the score row

/// **One tile of the score row: ring, name, one line.**
///
/// Every tile of the row is this view with another ``InsightsScoreTileModel``,
/// so they stand equally wide and equally tall whatever they show: the ring
/// at a fixed size, the name in the room of the row's longest name, and a
/// line that keeps its room when it is empty. No band word and no course: colour and number say the band, the
/// course stands on the score's page, which a tap opens.
struct InsightsScoreTile: View {
    let model: InsightsScoreTileModel
    /// The ring's side: ``ringDiameter`` in the row, the tile ring of every
    /// other surface in the grid of the accessibility sizes.
    var ringDiameter: CGFloat = InsightsScoreTile.ringDiameter
    /// The lines every name of the row gets (``nameLines(for:)``).
    var nameLines = 1
    /// Opens a score's page. The cycle's tile pushes its own page.
    let onOpen: (InsightsScoreCardDetail) -> Void

    /// The ring of a tile in the row.
    nonisolated static let ringDiameter: CGFloat = 60

    /// The lines the names of a row take: two as soon as one name has
    /// several words (it may wrap at the space), one otherwise. Every tile
    /// of the row reserves the same, so the rings, names and lines of a row
    /// stand level.
    nonisolated static func nameLines(for names: [String]) -> Int {
        names.map(ScoreRingTileLabel.lineLimit(for:)).max() ?? 1
    }

    private var card: InsightsScoreTileCard {
        InsightsScoreTileCard(model: model, ringDiameter: ringDiameter, nameLines: nameLines)
    }

    var body: some View {
        Group {
            switch model.destination {
            case let .score(detail):
                Button {
                    onOpen(detail)
                } label: {
                    card
                }
            case .cycle:
                NavigationLink {
                    CycleScreen()
                } label: {
                    card
                }
            }
        }
        .hlPressable(hover: .lift) // Press feedback, the card rises under the pointer
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: model.spokenLabel))
        .accessibilityHint(Text(String(localized: "Double-tap for the breakdown")))
        .accessibilityIdentifier("insights.scoreCard.\(model.id)")
    }
}

/// The card of a score row tile, without its tap: the dial at the top, the
/// name under it in the room of ``nameLines`` lines, the line at the foot.
/// Its height depends on the ring, the text size and ``nameLines`` alone,
/// never on what the tile shows.
struct InsightsScoreTileCard: View {
    let model: InsightsScoreTileModel
    var ringDiameter: CGFloat = InsightsScoreTile.ringDiameter
    var nameLines = 1

    /// How far name and line may reach into the card's inset on each side:
    /// a tile of the row is narrower than its longest name plus two insets.
    nonisolated static let insetReach: CGFloat = HLSpace.md

    /// How far a name may shrink before it is cut. The longest glossary name
    /// ("Gesundheitsscore") is a hair wider than the narrowest tile.
    nonisolated static let nameMinimumScale: CGFloat = 0.85

    /// How far the line may shrink before it is cut.
    nonisolated static let lineMinimumScale: CGFloat = 0.8

    var body: some View {
        HLCard {
            VStack(spacing: 0) {
                dial
                    .accessibilityHidden(true) // The tile speaks as one element.
                name
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, -Self.insetReach)
                    .padding(.top, HLSpace.sm)
                    .padding(.bottom, HLSpace.xxs)
                // Its room is always there and always one line of the role
                // tall, whether the line is empty, whole or shrunk to fit.
                ZStack {
                    ScoreRowReservedLines(count: 1, role: .footnote)
                    if let line = model.line {
                        Text(verbatim: line)
                            .hlText(.footnote)
                            .lineLimit(1)
                            .minimumScaleFactor(Self.lineMinimumScale)
                            .accessibilityIdentifier("insights.scoreCard.line")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, -Self.insetReach)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// The name over the room of the row's lines. A single word is never
    /// split: it stays on one line and shrinks a little before it is cut.
    private var name: some View {
        ZStack(alignment: .top) {
            ScoreRowReservedLines(count: nameLines, role: .tileLabel)
            ScoreRowTileName(name: model.name)
        }
    }

    @ViewBuilder
    private var dial: some View {
        switch model.dial {
        case let .score(fraction, value, tone, isLoad):
            HLScoreRingLockup(
                fraction: fraction,
                value: value,
                tone: tone,
                isLoad: isLoad,
                diameter: ringDiameter,
                accessibilityLabel: model.statement,
                accessibilityDetail: model.spokenDetail
            )
        case let .cycle(ring, day):
            InsightsCycleDial(model: ring, day: day, diameter: ringDiameter)
        }
    }
}

/// The name of a score row tile, in the tile label role.
private struct ScoreRowTileName: View {
    let name: String

    var body: some View {
        Text(verbatim: name)
            .hlText(.tileLabel, status: HLText.primary)
            .lineLimit(ScoreRingTileLabel.lineLimit(for: name))
            .minimumScaleFactor(InsightsScoreTileCard.nameMinimumScale)
            .allowsTightening(true)
    }
}

/// Invisible lines that hold the room of `count` lines of a text role.
private struct ScoreRowReservedLines: View {
    let count: Int
    let role: HLTextRole

    var body: some View {
        Text(verbatim: Array(repeating: "X", count: max(1, count)).joined(separator: "\n"))
            .font(role.font)
            .hidden()
            .accessibilityHidden(true)
    }
}

// MARK: - The label under a score ring

/// The name under a score ring, in the tile label role. It takes the room of
/// the lines it may use: one for a single word, two for a name of several
/// words, so a one-word tile has no empty line under its name. The rings of
/// a row stay level, because every face stands at the top of its tile. At
/// the tile label's size the longest name ("Gesundheitsscore") fits a tile
/// whole, so every name of a row has the same size; a name of several words
/// wraps at a space. Only at the accessibility sizes may a single word shrink
/// rather than break into syllables.
struct ScoreRingTileLabel: View {
    let title: String
    let color: Color

    /// A word is never split; a single word shrinks this far before it would.
    nonisolated static func lineLimit(for title: String) -> Int {
        title.split(whereSeparator: \.isWhitespace).count > 1 ? 2 : 1
    }

    /// The invisible text that holds the room of ``lineLimit(for:)`` lines.
    nonisolated static func reservedText(for title: String) -> String {
        Array(repeating: "X", count: lineLimit(for: title)).joined(separator: "\n")
    }

    /// How far a single word may shrink at the accessibility sizes.
    nonisolated static let minimumScale: CGFloat = 0.7

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The shrink a name may take at `size`: none below the accessibility
    /// sizes, so every name of a row stands at the size of the role; only
    /// there a single word shrinks rather than break into syllables.
    nonisolated static func minimumScale(at size: DynamicTypeSize) -> CGFloat {
        size.isAccessibilitySize ? minimumScale : 1
    }

    var body: some View {
        ZStack(alignment: .top) {
            // The lines the name may take hold the room.
            Text(verbatim: Self.reservedText(for: title))
                .hlText(.tileLabel)
                .hidden()
                .accessibilityHidden(true)
            Text(title)
                .hlText(.tileLabel, status: color)
                .lineLimit(Self.lineLimit(for: title))
                .minimumScaleFactor(Self.minimumScale(at: dynamicTypeSize))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        // The name may reach into the card's inset: at the narrowest tile
        // (128 pt, five in a row on the iPad) "Gesundheitsscore" then fits
        // whole at the size of its neighbours instead of being cut.
        .padding(.horizontal, -Self.insetReach)
    }

    /// How far a name may reach into the card's inset on each side.
    nonisolated static let insetReach: CGFloat = HLSpace.sm
}
