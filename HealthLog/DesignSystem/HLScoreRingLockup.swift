import SwiftUI

/// **A score ring as a screen shows it: the one way a screen shows a score.**
///
/// The ring in the band's colour with the number in its centre, and nothing
/// under or beside it that words the band: colour and number say it. The
/// band's word ("gut", "mittel", "niedrig"; for a load "niedrig", "mittel",
/// "hoch") is spoken, in the ring's VoiceOver label ("Bereitschaft 78 von
/// 100, gut"), and painted nowhere. A score without a band draws the neutral
/// ring; a score that is not about today the track alone with a dash in its
/// centre, spoken "not from today" where the band's word would stand.
///
/// The rule has no switch and no exception per caller. A line of other
/// content (a stale score's "Zuletzt 81 am 24.11.", a device's own value,
/// the health score's setter line) is the caller's and stays.
///
/// Every score ring of a screen goes through this view
/// (`ScoreRingRuleTests`); only a row-sized ring of a score's parts uses
/// ``HLScoreRing`` directly, neutral.
struct HLScoreRingLockup: View {
    let fraction: Double
    /// The text in the ring: the number. A ring that shows its track alone
    /// sets the dash itself, whatever it is handed.
    let value: String?
    /// A unit line under the value, for a ring that is no 0 to 100 score.
    var unit: String?
    let tone: HLScoreRingTone
    /// The score is a load (stress, strain): its spoken word reads low to high.
    var isLoad = false
    var diameter: CGFloat = HLScoreRingLockup.tileDiameter
    /// The ring's statement for VoiceOver without the band word ("Bereitschaft
    /// 84 von 100"); the lockup adds the word (``spokenLabel(_:tone:isLoad:detail:)``).
    let accessibilityLabel: String
    /// What VoiceOver reads after the band word (a provisional mark, a
    /// footnote), already punctuated between its parts.
    var accessibilityDetail: String?

    /// The ring of a tile and of the start page.
    nonisolated static let tileDiameter: CGFloat = 96

    /// The ring at the head of every score page (mockup C: 64 pt).
    nonisolated static let pageDiameter: CGFloat = 64

    var body: some View {
        HLScoreRing(
            fraction: fraction,
            value: value,
            label: unit,
            tone: tone,
            accessibilityLabel: Self.spokenLabel(
                accessibilityLabel,
                tone: tone,
                isLoad: isLoad,
                detail: accessibilityDetail
            )
        )
        .frame(width: diameter, height: diameter)
    }

    /// The spoken label with the band word after it ("Bereitschaft 84 von
    /// 100, gut"), then the detail as a sentence of its own. A score that is
    /// not about today takes "not from today" in the word's place
    /// ("Bereitschaft, nicht von heute. Zuletzt 81 am 24.11."). A neutral
    /// ring and one without any score keep their label and take no word.
    nonisolated static func spokenLabel(
        _ label: String,
        tone: HLScoreRingTone,
        isLoad: Bool,
        detail: String? = nil
    ) -> String {
        var spoken = label
        if let word = tone.spokenWord(isLoad: isLoad) {
            spoken += ", \(word)"
        }
        guard let detail, !detail.isEmpty else { return spoken }
        return "\(spoken). \(detail)"
    }
}

extension HLScoreRingTone {
    /// The tone of the health score's ring: the band of the number where the
    /// server sent one (`numberBand`), else its band (``HealthScore/ringBand``).
    static func healthScore(_ band: HealthScoreBand?) -> HLScoreRingTone {
        .resolve(serverBand: band?.rawValue, hasValue: true)
    }
}
