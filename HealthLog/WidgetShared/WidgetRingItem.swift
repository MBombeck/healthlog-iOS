import Foundation

// What the ring blocks show, as plain values, and their measurements
// (#379). The iPhone fills these from its snapshot, the Watch can fill
// them from its own; `WidgetRingBlocks.swift` draws them for both.

/// Every ring a widget can show: the rings of the Home score row by their
/// server ids, and the steps of the day (#379).
///
/// Active energy, exercise minutes and stand hours are never on this list.
/// The Human Interface Guidelines forbid Move, Exercise and Stand progress in
/// any ring but Apple's own.
public enum WidgetRingKind: String, CaseIterable, Sendable, Codable, Identifiable {
    case health = "HEALTH_SCORE"
    case sleep = "SLEEP_SCORE"
    case readiness = "READINESS"
    case recovery = "RECOVERY_SCORE"
    case medications = "MED_COMPLIANCE"
    case cycle = "CYCLE"
    /// Not a ring of the server: the day's step total against the person's
    /// own target range.
    case steps = "STEPS"

    public var id: String {
        rawValue
    }

    /// The one symbol of the ring, wherever a widget draws it.
    public var symbol: String {
        switch self {
        case .health: "heart.fill"
        case .sleep: "moon.fill"
        case .readiness: "bolt.fill"
        case .recovery: "battery.75percent"
        case .medications: "pills.fill"
        case .cycle: "drop.fill"
        case .steps: "shoeprints.fill"
        }
    }

    /// What a tap opens: the score's own page, the medications, the cycle,
    /// the steps.
    public var link: URL? {
        switch self {
        case .health, .sleep, .readiness, .recovery: URL(string: "healthlog://score/\(rawValue)")
        case .medications: URL(string: "healthlog://medications")
        case .cycle: URL(string: "healthlog://cycle")
        case .steps: URL(string: "healthlog://insights/steps")
        }
    }
}

/// How "My rings" draws its rings.
public enum WidgetRingLook: String, CaseIterable, Sendable {
    /// Closed rings of one size, side by side.
    case sideBySide
    /// Open three-quarter arcs, one inside the other.
    case nested
    /// The first ring large, the others as values beside it.
    case large
}

/// One ring with its words, ready to paint.
struct WidgetRingItem: Identifiable, Equatable, Sendable {
    let kind: WidgetRingKind
    let name: String
    /// The line under the name: "today", "of 8,000", "no value yet".
    let detail: String
    /// `nil` draws the short bar in place of a number.
    let value: String?
    let fraction: Double
    let tone: HLScoreRingTone
    /// The band as a shape, where the system drops colours. `nil` without one.
    let bandSymbol: String?
    /// The server's one line about the score, for the large size.
    let line: String?
    /// One value per day, oldest first. Only the steps carry one.
    let trend: [Double]
    /// The day of a number that is not from today ("Mon"), beside its symbol.
    /// The Watch keeps such a number in the neutral colour (#370).
    let note: String?
    /// The symbol of what the value is waiting for, in place of the ring's
    /// own: a dose being sent, a finished day. Such a ring needs no band shape
    /// besides (#370).
    let state: String?
    /// The line names a medication.
    let isDetailPrivate: Bool
    let spoken: WidgetSpokenLabel

    var id: String {
        kind.rawValue
    }

    var symbol: String {
        state ?? kind.symbol
    }

    init(
        kind: WidgetRingKind,
        name: String,
        detail: String,
        value: String?,
        fraction: Double,
        tone: HLScoreRingTone,
        bandRaw: String? = nil,
        line: String? = nil,
        trend: [Double] = [],
        note: String? = nil,
        state: String? = nil,
        isDetailPrivate: Bool = false,
        spokenParts: [String?]
    ) {
        self.kind = kind
        self.name = name
        self.detail = detail
        self.value = value
        self.fraction = value == nil ? 0 : max(0, min(1, fraction))
        self.tone = tone
        bandSymbol = tone.band == nil || state != nil ? nil : WidgetTintPolicy.healthScoreBandSymbol(band: bandRaw?.lowercased())
        self.line = line
        self.trend = trend
        self.note = note
        self.state = state
        self.isDetailPrivate = isDetailPrivate
        spoken = .make(name: name, parts: spokenParts)
    }

    /// While private values are hidden the arc and the band say as much as
    /// the number does, so all three go.
    var hidden: WidgetRingItem {
        WidgetRingItem(copying: self, value: value, fraction: 0, tone: .neutral, bandSymbol: nil)
    }

    private init(copying item: WidgetRingItem, value: String?, fraction: Double, tone: HLScoreRingTone, bandSymbol: String?) {
        kind = item.kind
        name = item.name
        detail = item.detail
        self.value = value
        self.fraction = fraction
        self.tone = tone
        self.bandSymbol = bandSymbol
        line = nil
        trend = []
        note = nil
        state = item.state
        isDetailPrivate = item.isDetailPrivate
        spoken = item.spoken
    }
}

extension WidgetRingContent {
    /// Any ring in the small round sizes.
    init(_ item: WidgetRingItem) {
        self.init(
            symbol: item.symbol,
            bandSymbol: item.bandSymbol,
            value: item.value ?? Self.missing,
            fraction: item.fraction,
            tone: item.tone,
            spoken: item.spoken,
            note: item.note
        )
    }
}

/// The measurements of the nested arcs: diameter, stroke and gap in points
/// on a 393 point wide iPhone, by size and number of arcs. Every other size
/// scales them.
///
/// An arc starts at 12 o'clock, runs clockwise and ends at 9 o'clock. It
/// never closes and never overlaps, which is what keeps it apart from
/// Apple's Activity rings.
struct WidgetArcLayout: Equatable, Sendable {
    let diameter: CGFloat
    let stroke: CGFloat
    let gap: CGFloat

    /// The full track as a part of the circle.
    static let sweep: Double = 0.75

    enum Size: Sendable {
        case small, medium, large
        /// The Lock Screen rectangle and the two Watch heights.
        case lockScreen, watch40, watch46
    }

    /// The most arcs a size can hold.
    static func maximum(_ size: Size) -> Int {
        switch size {
        case .small, .medium: 3
        case .large: 4
        case .lockScreen, .watch40, .watch46: 2
        }
    }

    static func make(_ size: Size, count: Int) -> WidgetArcLayout? {
        switch (size, count) {
        case (.small, 2): .init(diameter: 120, stroke: 11, gap: 8)
        case (.small, 3): .init(diameter: 120, stroke: 9, gap: 7.5)
        case (.medium, 2): .init(diameter: 126, stroke: 12, gap: 10)
        case (.medium, 3): .init(diameter: 126, stroke: 10, gap: 7)
        case (.large, 1): .init(diameter: 276, stroke: 24, gap: 0)
        case (.large, 2): .init(diameter: 276, stroke: 22, gap: 16)
        case (.large, 3): .init(diameter: 276, stroke: 20, gap: 14)
        case (.large, 4): .init(diameter: 276, stroke: 17, gap: 11)
        case (.lockScreen, 2): .init(diameter: 64, stroke: 7, gap: 5)
        case (.watch40, 2): .init(diameter: 62, stroke: 7, gap: 5)
        case (.watch46, 2): .init(diameter: 72, stroke: 8, gap: 6)
        default: nil
        }
    }

    /// The arcs of a rectangle `height` points high: the Lock Screen's 72,
    /// the small Watch's 69.5, the large Watch's 80.5.
    static func rectangle(height: CGFloat) -> Size {
        if height >= 78 { return .watch46 }
        return height >= 71 ? .lockScreen : .watch40
    }

    func scaled(by factor: CGFloat) -> WidgetArcLayout {
        .init(diameter: diameter * factor, stroke: stroke * factor, gap: gap * factor)
    }

    /// The radius of arc `index`, counted from the outside, at the middle of
    /// its stroke.
    func radius(_ index: Int) -> CGFloat {
        diameter / 2 - centre(index)
    }

    /// How far the middle of arc `index` lies under the top of the outer
    /// circle. Its symbol and number stand on this line.
    func centre(_ index: Int) -> CGFloat {
        CGFloat(index) * (stroke + gap) + stroke / 2
    }

    /// From the left edge of the arcs to where their starts end.
    func startEdge(spacing: CGFloat) -> CGFloat {
        diameter / 2 - stroke / 2 - spacing
    }
}
