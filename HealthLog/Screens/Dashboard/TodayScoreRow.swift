import SwiftUI

/// One score of the row on Home, resolved for display. Nothing in it is
/// computed here: the number and the band are the server's.
struct TodayScoreTile: Identifiable, Equatable {
    enum Score: String, CaseIterable {
        case health
        case sleep
        case readiness
        /// Server 1.51 (#232): the rings a person may add by hand.
        case recovery
        case medications
        case cycle

        /// The derived metric whose detail a tap opens; `nil` for the health
        /// score, which has a detail of its own, and for the medications and
        /// the cycle, which open their own pages.
        var derivedMetric: String? {
            switch self {
            case .health, .medications, .cycle: nil
            case .sleep: "SLEEP_SCORE"
            case .readiness: "READINESS"
            case .recovery: "RECOVERY_SCORE"
            }
        }

        /// The ring id this tile answers to in `DailyMorning.heroRings`.
        init(_ ring: HeroRingID) {
            switch ring {
            case .healthScore: self = .health
            case .sleepScore: self = .sleep
            case .readiness: self = .readiness
            case .recovery: self = .recovery
            case .medCompliance: self = .medications
            case .cycle: self = .cycle
            }
        }
    }

    let id: Score
    /// The score's full name, for VoiceOver and the detail it opens.
    let name: String
    /// The name under the ring: the server's short form where it sends one,
    /// else the full name. No short form lives in the app. With the ring's
    /// place it is the only thing that says which score this is; a ring has
    /// no colour of its own.
    let shortName: String
    /// The text in the ring: the number, or the dash of a score that is not
    /// from today.
    let value: String
    let fraction: Double
    /// The band's colour, the neutral ink without a band, the bare track
    /// for a score that is not from today.
    let tone: HLScoreRingTone
    /// The score rests on an earlier day: no number, no band, and "not
    /// from today" under its name.
    let isStale: Bool
    /// The last value and its day, worded by the server ("Last 81 on Nov
    /// 24"), for a score that is not from today. Spoken, never drawn here:
    /// it stands on the score's page.
    let lastValueLine: String?
    /// Where the tile leads on the web.
    let href: String?
    /// What VoiceOver reads before the band word.
    let spokenBase: String

    /// The whole statement for VoiceOver, the band's word included. What
    /// explains the score (the pillar its number leaves unsaid, the time
    /// asleep, a device's own value) stands on the score's page, not here.
    var spokenLabel: String {
        HLScoreRingLockup.spokenLabel(spokenBase, tone: tone, isLoad: false, detail: lastValueLine)
    }
}

/// The score row's content, decided without a view: which rings stand, in
/// which order, and what each shows.
@MainActor
enum TodayScoreRowPresentation {
    /// The health score from the digest, then the sleep score and readiness
    /// from the morning read. A score the server left out has no ring, and
    /// neither has one whose module is off: the sleep score is the sleep
    /// module's, readiness the recovery module's (the web's `score-ring:`
    /// owners).
    ///
    /// `shortLabels`: the server lists `daily.scores-short-labels`. Only then
    /// is a `shortLabel` shown, exactly as delivered; without the key or
    /// without the field the full glossary name stands.
    static func tiles(
        digest: DailyDigest?,
        morning: DailyMorning?,
        shortLabels: Bool = ServerFeatureKeys.isOpen(.dailyScoresShortLabels),
        heroRings: Bool = ServerFeatureKeys.isOpen(.dashboardHeroRings),
        isModuleEnabled: (ModuleKey) -> Bool = { _ in true }
    ) -> [TodayScoreTile] {
        // Server 1.51: the rings the person chose, in their order, exactly
        // as the server resolved them. A morning cached before the field
        // keeps the row it had.
        if heroRings, let shown = morning?.heroRings?.shownRings {
            return chosenTiles(shown, digest: digest, scores: morning?.scores, shortLabels: shortLabels)
        }
        var tiles: [TodayScoreTile] = []
        if let score = digest?.score {
            tiles.append(health(score, shortLabels: shortLabels))
        }
        if let sleep = morning?.scores?.sleep, isModuleEnabled(.sleep) {
            tiles.append(morningTile(.sleep, sleep, shortLabels: shortLabels))
        }
        if let readiness = morning?.scores?.readiness, isModuleEnabled(.recovery) {
            tiles.append(morningTile(.readiness, readiness, shortLabels: shortLabels))
        }
        return tiles
    }

    static func name(of score: TodayScoreTile.Score) -> String {
        switch score {
        case .health: TodayHeroCopy.scoreLabel
        case .sleep: InsightsDerivedCopy.title(for: "SLEEP_SCORE")
        case .readiness: InsightsDerivedCopy.title(for: "READINESS")
        case .recovery: InsightsDerivedCopy.title(for: "RECOVERY_SCORE")
        case .medications: String(localized: "Medications")
        case .cycle: String(localized: "Cycle")
        }
    }

    /// The tiles of `shown`, in its order. A ring whose data the morning
    /// does not carry has no tile; nothing is filled in or reordered.
    private static func chosenTiles(
        _ shown: [HeroRingID],
        digest: DailyDigest?,
        scores: DailyMorning.Scores?,
        shortLabels: Bool
    ) -> [TodayScoreTile] {
        shown.compactMap { ring in
            switch ring {
            case .healthScore: digest?.score.map { health($0, shortLabels: shortLabels) }
            case .sleepScore: scores?.sleep.map { morningTile(.sleep, $0, shortLabels: shortLabels) }
            case .readiness: scores?.readiness.map { morningTile(.readiness, $0, shortLabels: shortLabels) }
            case .recovery: scores?.recovery.map { morningTile(.recovery, $0, shortLabels: shortLabels) }
            case .medCompliance:
                scores?.medications.map { countTile(.medications, $0, centre: $0.line, shortLabels: shortLabels) }
            case .cycle:
                scores?.cycle.map { countTile(.cycle, $0, centre: $0.cycle.map { String($0.day) }, shortLabels: shortLabels) }
            }
        }
    }

    /// A ring whose centre shows something other than its score: today's
    /// dose tally ("2/3"), the cycle day ("12"). The fill and the band are
    /// the server's, a ring without a band stands in the neutral ink.
    private static func countTile(
        _ id: TodayScoreTile.Score,
        _ score: DailyMorning.Score,
        centre: String?,
        shortLabels: Bool
    ) -> TodayScoreTile {
        let tile = morningTile(id, score, shortLabels: shortLabels)
        guard let centre, !tile.isStale else { return tile }
        return TodayScoreTile(
            id: id,
            name: tile.name,
            shortName: tile.shortName,
            value: centre,
            fraction: tile.fraction,
            tone: tile.tone,
            isStale: false,
            lastValueLine: nil,
            href: tile.href,
            spokenBase: "\(tile.name), \(score.line ?? centre)"
        )
    }

    private static func health(_ score: DailyDigest.Score, shortLabels: Bool) -> TodayScoreTile {
        TodayScoreTile(
            id: .health,
            name: name(of: .health),
            shortName: (shortLabels ? score.shortLabel : nil) ?? name(of: .health),
            value: String(Int(score.value.rounded())),
            fraction: max(0, min(1, score.value / 100)),
            tone: TodayHeroScoreRing.ringTone(score),
            isStale: false,
            lastValueLine: nil,
            href: nil,
            spokenBase: TodayHeroScoreRing.ringAccessibilityBase(score)
        )
    }

    private static func morningTile(
        _ id: TodayScoreTile.Score,
        _ score: DailyMorning.Score,
        shortLabels: Bool
    ) -> TodayScoreTile {
        let ring = score.ring
        let name = name(of: id)
        let tone = TodayMorningPresentation.ringTone(ring)
        // The ring's label adds the band's word or "not from today" itself.
        let base = ring.shownScore.map { String(localized: "\(name) \(String($0)) of 100") } ?? name
        return TodayScoreTile(
            id: id,
            name: name,
            shortName: (shortLabels ? score.shortLabel : nil) ?? name,
            value: TodayMorningPresentation.ringValueText(ring),
            fraction: TodayMorningPresentation.ringFraction(ring),
            tone: tone,
            isStale: tone == .notToday,
            lastValueLine: tone == .notToday ? score.line : nil,
            href: score.href.isEmpty ? nil : score.href,
            spokenBase: base
        )
    }
}

/// How the score row stands at a text size. One card at every width
/// (`docs/ui-standards.md` section 16).
enum TodayScoreRowLayout {
    /// The ring, three to a row on the phone.
    static let sharedRingDiameter: CGFloat = 84
    /// Room between two rings of the row.
    static let ringSpacing: CGFloat = HLSpace.sm

    /// The ring's diameter in a row `rowWidth` wide: 84 pt, less where the
    /// narrowest window does not hold three of them. Not yet measured, 84.
    static func ringDiameter(rowWidth: CGFloat, count: Int) -> CGFloat {
        guard rowWidth > 0, count > 0 else { return sharedRingDiameter }
        let share = (rowWidth - ringSpacing * CGFloat(count - 1)) / CGFloat(count)
        return min(sharedRingDiameter, max(0, floor(share)))
    }

    /// The narrowest place a ring may have once the row wraps: the ring and
    /// room for its name under it.
    static let wrapTileMinimum: CGFloat = 104

    /// Rings per line. Up to three they stand side by side as they always
    /// have. From four on (server 1.51, #232: a person may choose more)
    /// as many as fit at ``wrapTileMinimum``; where they do not all fit the
    /// row wraps into even lines, like the web: four as two by two on a
    /// phone, five and six three to a line. Never fewer than two. Not yet
    /// measured, three.
    static func columns(count: Int, rowWidth: CGFloat) -> Int {
        guard count > 3 else { return max(1, count) }
        let fit = rowWidth > 0 ? Int((rowWidth + ringSpacing) / (wrapTileMinimum + ringSpacing)) : 3
        let capacity = max(2, fit)
        guard count > capacity else { return count }
        let lines = (count + capacity - 1) / capacity
        return (count + lines - 1) / lines
    }

    /// `items` cut into lines of `columns`, in order; the last may be short.
    static func lines<T>(_ items: [T], columns: Int) -> [[T]] {
        let size = max(1, columns)
        return stride(from: 0, to: items.count, by: size).map { Array(items[$0 ..< min($0 + size, items.count)]) }
    }

    /// The ring beside its name, at the accessibility sizes.
    static let besideRingDiameter: CGFloat = 72
    /// How far a name under a ring may shrink on its one line.
    static let nameMinimumScale: CGFloat = 0.7

    enum Form: Equatable {
        /// The rings side by side, each with its name under it.
        case row
        /// One score under the other, the name beside its ring: a third of
        /// a phone has no room for a name at the accessibility sizes.
        case lines
    }

    static func form(textSize: DynamicTypeSize) -> Form {
        textSize.isAccessibilitySize ? .lines : .row
    }
}

// MARK: - The row

/// **The score row on Home** (server 1.50, #203): the health score, last
/// night's sleep score and today's readiness, each a door to its own page.
///
/// A ring in the colour of its band with its number, and the score's short
/// name under it. Nothing else: no heading, no line about the score, no
/// device value. All of that stands on the score's page, one tap away. A
/// score that is not from today shows the bare track with a dash and "not
/// from today" under its name, at every size.
///
/// One card at every width, the rings side by side; at the accessibility
/// text sizes one under the other with the name beside the ring. Every ring
/// is ``HLScoreRingLockup``.
struct TodayScoreRow: View {
    let tiles: [TodayScoreTile]
    let onOpen: (TodayScoreTile) -> Void

    /// The row's own width; the rings never widen it, so it cannot feed back.
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !tiles.isEmpty {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("insights.scores.regionLabel"))
                .accessibilityIdentifier("dashboard.scores")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch TodayScoreRowLayout.form(textSize: dynamicTypeSize) {
        case .row:
            // One grid: every ring the same size, every line the same
            // columns, a short last line holding its places unseen.
            let rowWidth = width - HLLayout.cardInset * 2
            let columns = TodayScoreRowLayout.columns(count: tiles.count, rowWidth: rowWidth)
            let diameter = TodayScoreRowLayout.ringDiameter(rowWidth: rowWidth, count: columns)
            HLCard {
                VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                    ForEach(Array(TodayScoreRowLayout.lines(tiles, columns: columns).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: TodayScoreRowLayout.ringSpacing) {
                            ForEach(line) { tile in
                                TodayScoreFace(tile: tile, form: .ringOverName, ringDiameter: diameter) { onOpen(tile) }
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(0 ..< columns - line.count, id: \.self) { _ in
                                Color.clear
                                    .frame(maxWidth: .infinity, maxHeight: 0)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        case .lines:
            HLCard {
                VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                    ForEach(tiles) { tile in
                        TodayScoreFace(tile: tile, form: .ringBesideName) { onOpen(tile) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// One score: its ring with its name, the whole of it a button.
struct TodayScoreFace: View {
    enum Form {
        /// The phone's shared tile: the ring, the name under it.
        case ringOverName
        /// A tile or a line of its own: the ring, the name beside it.
        case ringBesideName
    }

    let tile: TodayScoreTile
    let form: Form
    /// The ring over its name, sized to the row.
    var ringDiameter: CGFloat = TodayScoreRowLayout.sharedRingDiameter
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            face
                .contentShape(Rectangle())
        }
        .hlPressable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: tile.spokenLabel))
        .accessibilityHint(Text(verbatim: TodayHeroCopy.ringLink(metric: tile.name)))
        .accessibilityIdentifier("dashboard.scores.\(tile.id.rawValue)")
    }

    @ViewBuilder
    private var face: some View {
        switch form {
        case .ringOverName:
            VStack(spacing: HLSpace.sm) {
                ring(ringDiameter)
                // The names are long words in every language: one line,
                // a little smaller before a word is cut.
                Text(verbatim: tile.shortName)
                    .hlText(.rowValue)
                    .lineLimit(1)
                    .minimumScaleFactor(TodayScoreRowLayout.nameMinimumScale)
                staleNote
            }
            .frame(maxWidth: .infinity, alignment: .top)
        case .ringBesideName:
            HStack(alignment: .center, spacing: HLLayout.cardGap) {
                ring(TodayScoreRowLayout.besideRingDiameter)
                VStack(alignment: .leading, spacing: HLRowMetrics.labelSpacing) {
                    Text(verbatim: tile.shortName)
                        .hlText(.rowTitle)
                        .fixedSize(horizontal: false, vertical: true)
                    staleNote
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// "Not from today" under the name, the one line a ring ever gets.
    @ViewBuilder
    private var staleNote: some View {
        if tile.isStale {
            Text("insights.derived.scoreRing.notToday")
                .hlText(.rowStatus)
                .lineLimit(1)
                .minimumScaleFactor(TodayScoreRowLayout.nameMinimumScale)
                .accessibilityIdentifier("dashboard.scores.notFromToday")
        }
    }

    private func ring(_ diameter: CGFloat) -> some View {
        HLScoreRingLockup(
            fraction: tile.fraction,
            value: tile.value,
            tone: tile.tone,
            diameter: diameter,
            accessibilityLabel: tile.spokenBase
        )
    }
}

/// The row's footprint while the two reads are in flight.
struct TodayScoreRowSkeleton: View {
    var body: some View {
        HLCard {
            HStack(alignment: .top, spacing: HLSpace.sm) {
                ForEach(0 ..< 3, id: \.self) { _ in
                    HLSkeleton(
                        .circle,
                        width: TodayScoreRowLayout.sharedRingDiameter,
                        height: TodayScoreRowLayout.sharedRingDiameter
                    )
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityHidden(true) // Decorative: nothing to read yet.
    }
}
