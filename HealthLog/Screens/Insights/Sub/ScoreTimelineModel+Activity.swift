import Foundation

// The activity pillar's two parts in "Berechnung" (server 1.51, #228).
// Since 1.51 the ACTIVITY pillar is the higher of a steps part and an
// exercise part; the served method lists both as unweighted inputs after
// ACTIVITY, and the page names them as the web does.

extension ScoreTimelineModel {
    /// The name of one of the activity pillar's parts in "Berechnung"
    /// (`ACTIVITY_STEPS`, `ACTIVITY_EXERCISE`), `nil` for every other key.
    nonisolated static func activityPartName(_ key: String) -> String? {
        switch key {
        case "ACTIVITY_STEPS": String(localized: "Steps")
        case "ACTIVITY_EXERCISE": String(localized: "Exercise minutes")
        default: nil
        }
    }
}
