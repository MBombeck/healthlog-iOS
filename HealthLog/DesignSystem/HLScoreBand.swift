import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// The band of a 0 to 100 score, as every score ring colours and speaks it.
///
/// A ring's colour always means the band, on the web and in the app: good,
/// fair, low. Which score a ring belongs to is said by its symbol and its
/// name, never by a colour of its own. The band is the server's; the app
/// sets no thresholds. A load (stress, strain) is banded the other way round
/// by the server, so its `good` is a low load.
public enum HLScoreBand: String, Sendable, Equatable, CaseIterable {
    case good
    case fair
    case low

    /// The server's token (`green`, `yellow`, `red`, any case). Any other
    /// token, or none, is no band: the ring stays neutral.
    public init?(serverBand: String?) {
        switch serverBand?.lowercased() {
        case "green": self = .good
        case "yellow": self = .fair
        case "red": self = .low
        default: return nil
        }
    }
}

/// What a score ring shows.
public enum HLScoreRingTone: Sendable, Equatable {
    /// A score with a band: the arc in the band's colour.
    case band(HLScoreBand)
    /// A score without a band (a device's own number, Rest mode, a part of a
    /// score): the arc in the neutral ink.
    case neutral
    /// A score that rests on an earlier day: the track alone, the dash in
    /// its centre and no number. Spoken, "not from today" stands where the
    /// band's word would.
    case notToday
    /// No score at all (not enough data, nothing loaded): the track alone
    /// with the dash.
    case empty

    /// What stands in the centre of a ring that shows its track alone.
    public static let trackOnlyMark = "—"

    /// The tone of a ring: empty without a value, the track alone for a
    /// value that is not about today, the band's where the server sent one,
    /// neutral otherwise.
    public static func resolve(serverBand: String?, hasValue: Bool, isFromToday: Bool = true) -> HLScoreRingTone {
        guard hasValue else { return .empty }
        guard isFromToday else { return .notToday }
        return HLScoreBand(serverBand: serverBand).map(HLScoreRingTone.band) ?? .neutral
    }

    /// The band, when the ring carries one.
    public var band: HLScoreBand? {
        if case let .band(band) = self { band } else { nil }
    }

    /// `true` for a ring that draws its track and no arc, with the dash in
    /// place of a number.
    public var showsTrackOnly: Bool {
        self == .notToday || self == .empty
    }

    /// The word spoken after the ring's label: the band's, "not from today"
    /// for a score that rests on an earlier day, none otherwise.
    public func spokenWord(isLoad: Bool = false) -> String? {
        switch self {
        case let .band(band): band.word(isLoad: isLoad)
        case .notToday: String(localized: "insights.derived.scoreRing.notToday")
        case .neutral, .empty: nil
        }
    }
}

public extension HLScoreBand {
    /// The band's word, spoken in a ring's label and painted at no ring, the
    /// same wherever a score stands (screens, widget): a score reads good, fair, low
    /// (`insights.derived.scoreRing.band.*`); a load reads low, moderate,
    /// high (`insights.scores.loadBand.*`), so a heavy stress is "high".
    /// The band's word in the legend of a score's ranges (the score page's
    /// "Berechnung": "70 bis 100, gut"). The one place a band is painted as a
    /// word on purpose: a legend that names the ranges has to say which is
    /// which. Never at a ring. `nil` for a band this build does not know.
    static func legendWord(serverBand: String?, isLoad: Bool = false) -> String? {
        HLScoreBand(serverBand: serverBand)?.word(isLoad: isLoad)
    }

    func word(isLoad: Bool = false) -> String {
        switch (self, isLoad) {
        case (.good, false): String(localized: "insights.derived.scoreRing.band.green")
        case (.fair, false): String(localized: "insights.derived.scoreRing.band.yellow")
        case (.low, false): String(localized: "insights.derived.scoreRing.band.red")
        case (.good, true): String(localized: "insights.scores.loadBand.green")
        case (.fair, true): String(localized: "insights.scores.loadBand.yellow")
        case (.low, true): String(localized: "insights.scores.loadBand.red")
        }
    }
}

/// The colours of the score rings, light and dark: the calm scale tuned for
/// red-green colour blindness that the web uses (`--score-good`,
/// `--score-fair`, `--score-low`, `--score-ink`, `--score-track`). The two
/// sides share these values; change them only together. The table they are
/// held to is the server repository's `docs/contributing/ui-standards.md`,
/// section "Score rings; colour is the band".
public enum HLScoreBandPalette {
    /// One token as sRGB hex, light and dark.
    public struct Token: Sendable, Equatable {
        public let light: UInt32
        public let dark: UInt32

        public var color: Color {
            #if canImport(UIKit) && !os(watchOS)
                Color(uiColor: UIColor { traits in
                    UIColor(Color(scoreHex: traits.userInterfaceStyle == .dark ? dark : light))
                })
            #else
                // The watch draws on black only.
                Color(scoreHex: dark)
            #endif
        }
    }

    public static let good = Token(light: 0x0B7F5C, dark: 0x3CC291)
    public static let fair = Token(light: 0xB9770A, dark: 0xECB354)
    public static let low = Token(light: 0xB23A32, dark: 0xDC5F58)
    /// The arc of a score without a band.
    public static let ink = Token(light: 0x4B4658, dark: 0xC9CDD8)
    /// The unfilled track of every score ring.
    public static let track = Token(light: 0xDAD8DE, dark: 0x44475A)

    public static func token(for band: HLScoreBand) -> Token {
        switch band {
        case .good: good
        case .fair: fair
        case .low: low
        }
    }

    /// The token of a ring's arc. A ring that shows its track alone draws no
    /// arc; it reads the ink so a caller never has to branch.
    public static func arcToken(for tone: HLScoreRingTone) -> Token {
        tone.band.map(token(for:)) ?? ink
    }

    public static func arc(for tone: HLScoreRingTone) -> Color {
        arcToken(for: tone).color
    }

    /// The fair band as text in the light appearance. The arc's amber reads
    /// at 3.5 to 1 on the card, enough for a ring (WCAG 1.4.11) but not for
    /// a number (1.4.3 asks 4.5 to 1); this darker step of the same amber
    /// reads at 5 to 1. Every other band keeps its arc colour as text.
    public static let fairText = Token(light: 0x946006, dark: fair.dark)

    /// The token a number of a score part is written in: the colour of its
    /// band, readable as text on the card in both appearances.
    public static func textToken(for band: HLScoreBand) -> Token {
        band == .fair ? fairText : token(for: band)
    }
}

public extension Text {
    /// A score number in the colour of the server's band; without a band it
    /// keeps the ink of its row. Only the number takes the colour, never the
    /// row (ui-standards section 14).
    func hlScoreBand(_ band: HLScoreBand?) -> Text {
        guard let band else { return self }
        return foregroundStyle(HLScoreBandPalette.textToken(for: band).color)
    }
}

private extension Color {
    init(scoreHex hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
