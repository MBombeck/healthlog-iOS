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

        /// The other way round.
        var ring: HeroRingID {
            switch self {
            case .health: .healthScore
            case .sleep: .sleepScore
            case .readiness: .readiness
            case .recovery: .recovery
            case .medications: .medCompliance
            case .cycle: .cycle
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
    /// The server's one short line (the time asleep, the heaviest pull on
    /// readiness), worded by the server. Drawn under the name only from the
    /// second stage of the module grid (#333); `nil` for the health
    /// score, which sends none.
    var line: String?

    /// The whole statement for VoiceOver, the band's word included. What
    /// explains the score (the pillar its number leaves unsaid, a device's
    /// own value) stands on the score's page, not here.
    var spokenLabel: String {
        spokenLabel(showingLine: false)
    }

    /// The statement with the short line where the row draws it.
    func spokenLabel(showingLine: Bool) -> String {
        let detail = showingLine && !isStale ? line ?? lastValueLine : lastValueLine
        return HLScoreRingLockup.spokenLabel(spokenBase, tone: tone, isLoad: false, detail: detail)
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
    static func chosenTiles(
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
            spokenBase: "\(tile.name), \(score.line ?? centre)",
            // The count ring's line is already its spoken centre.
            line: nil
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
            spokenBase: base,
            line: tone == .notToday ? nil : score.line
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

    /// The narrowest place a ring may have when more than three stand in
    /// one line: the ring tile's role (``HLTileRole/ring``), as on Insights.
    static let lineTileMinimum: CGFloat = HLTileRole.ring.minimumWidth

    enum Arrangement: Equatable {
        /// Every ring in one line, the row standing still.
        case fits
        /// One line wider than the card: `inView` rings in sight at the size
        /// they have when there are three, the rest a swipe away. Each ring
        /// stands in a place `tileWidth` wide.
        case scrolls(inView: Int, tileWidth: CGFloat)
    }

    /// The band's line for `count` rings in a card whose row is `rowWidth`
    /// wide (``HLScoreRingBandLayout``): the scrolling line runs out to the
    /// card's edges through its inset.
    static func band(count: Int, rowWidth: CGFloat) -> HLScoreRingBandLayout.Arrangement {
        HLScoreRingBandLayout.arrangement(
            width: rowWidth,
            count: count,
            minimum: lineTileMinimum,
            spacing: ringSpacing,
            bleed: HLLayout.cardInset,
            narrowest: scrollRingDiameter(rowWidth: rowWidth)
        )
    }

    /// Whether the row holds every ring or scrolls. Up to three it always
    /// holds them, as it always has. From four on (server 1.51, #232: a
    /// person may choose more) it holds them where each gets
    /// ``lineTileMinimum`` (iPad, mostly), and scrolls sideways where it does
    /// not: three in view on a phone, as many as fit on a wider row. Never a
    /// second line. Not yet measured, it scrolls with three in view.
    static func arrangement(count: Int, rowWidth: CGFloat) -> Arrangement {
        let band = band(count: count, rowWidth: rowWidth)
        return band.scrolls ? .scrolls(inView: band.inView, tileWidth: band.tileWidth) : .fits
    }

    /// The ring's diameter in a scrolling row: the same as with three.
    static func scrollRingDiameter(rowWidth: CGFloat) -> CGFloat {
        ringDiameter(rowWidth: rowWidth, count: 3)
    }

    /// A scrolling row's place per ring: `inView` places and their gaps,
    /// then a part of the next ring up to the card's edge (the scroll runs
    /// out to it through the card inset). Never narrower than the ring.
    static func scrollTileWidth(rowWidth: CGFloat, inView: Int) -> CGFloat {
        let place = HLScoreRingBandLayout.scrollPlace(
            width: rowWidth,
            inView: inView,
            spacing: ringSpacing,
            bleed: HLLayout.cardInset
        )
        return max(scrollRingDiameter(rowWidth: rowWidth), place)
    }

    /// From the second stage of the module grid (``HLLayout/pairMinimum``)
    /// the server's short line stands under the name; on the phone the ring
    /// and its name say enough, the line stands on the score's page.
    static func showsLine(rowWidth: CGFloat, textSize: DynamicTypeSize) -> Bool {
        HLLayout.stage(width: rowWidth, dynamicTypeSize: textSize) >= .pair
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
/// name under it. On the phone nothing else: no heading, no line about the
/// score, no device value; all of that stands on the score's page, one tap
/// away. From the second stage the server's short line joins the name. A
/// score that is not from today shows the bare track with a dash and "not
/// from today" under its name, at every size.
///
/// One card at every width, the rings side by side in one line
/// (``HLScoreRingBand``); from four rings, where they do not all fit, the
/// line scrolls with three in view. From the second stage of the module grid
/// the server's short line stands under the name. At the accessibility text
/// sizes one under the other with the name beside the ring. Every ring is
/// ``HLScoreRingLockup``.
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
            let rowWidth = width - HLLayout.cardInset * 2
            let diameter = TodayScoreRowLayout.band(count: tiles.count, rowWidth: rowWidth).scrolls
                ? TodayScoreRowLayout.scrollRingDiameter(rowWidth: rowWidth)
                : TodayScoreRowLayout.ringDiameter(rowWidth: rowWidth, count: tiles.count)
            let showsLine = TodayScoreRowLayout.showsLine(rowWidth: rowWidth, textSize: dynamicTypeSize)
            // The band of every score row (``HLScoreRingBand``): one line,
            // three standing still, from a fourth a swipe; the scrolling
            // line runs out to the card's edges.
            HLCard {
                HLScoreRingBand(
                    tiles,
                    minimumTileWidth: TodayScoreRowLayout.lineTileMinimum,
                    spacing: TodayScoreRowLayout.ringSpacing,
                    bleed: HLLayout.cardInset,
                    narrowestTile: diameter
                ) { tile in
                    TodayScoreFace(
                        tile: tile,
                        form: .ringOverName,
                        ringDiameter: diameter,
                        showsLine: showsLine
                    ) { onOpen(tile) }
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
    /// The server's short line under the name (from the second stage on).
    var showsLine = false
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            face
                .contentShape(Rectangle())
        }
        .hlPressable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: tile.spokenLabel(showingLine: showsLine && form == .ringOverName)))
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
                shortLine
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

    /// The server's line ("7 h 40 min asleep") under the name, where the
    /// row is wide enough for it. Already spoken in the ring's label.
    @ViewBuilder
    private var shortLine: some View {
        if showsLine, let line = tile.line {
            Text(verbatim: line)
                .hlText(.footnote)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(TodayScoreRowLayout.nameMinimumScale)
                .accessibilityIdentifier("dashboard.scores.line")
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
