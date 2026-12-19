import Foundation

/// **Home's score row with more than three rings** (server 1.51, #232).
/// Under `-uitest-hero-rings <count>` (with `-uitest-home-d`) the morning
/// carries the recovery, dose and cycle tiles and `heroRings`, whose `shown`
/// is the first `count` rings of one person's order (`all` for every ring).
/// The feature key `dashboard.hero-rings` comes from
/// `-hl.server.featureKeys` as usual. Invented values, worded in German as
/// the server would send them. For pictures only.
enum HeroRingsFixtures {
    static let argument = "-uitest-hero-rings"

    /// One person's order: the default three, then the cycle, the doses and
    /// the device's recovery.
    static let order = ["HEALTH_SCORE", "SLEEP_SCORE", "READINESS", "CYCLE", "MED_COMPLIANCE", "RECOVERY_SCORE"]

    /// How many rings the row shows, or `nil` when the overlay is off.
    static var count: Int? {
        let arguments = FixtureSwitches.arguments
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        let value = arguments[index + 1]
        return value == "all" ? order.count : Int(value).map { max(1, min(order.count, $0)) }
    }

    /// The tiles beyond sleep and readiness, to follow them in `scores`.
    static var extraScores: String {
        guard count != nil else { return "" }
        return #"""
        ,
           "recovery":{"ring":{"score":63,"band":null,"fresh":true,"asOfDay":"2026-11-27"},"line":"WHOOP","shortLabel":"Erholung","href":"/insights/scores/recovery"},
           "medications":{"ring":{"score":67,"band":"yellow","fresh":true,"asOfDay":"2026-11-27"},"line":"2/3","shortLabel":"Medikamente","href":"/medications"},
           "cycle":{"ring":{"score":43,"band":null,"fresh":true,"asOfDay":"2026-11-27"},"line":"Tag 12","shortLabel":"Zyklus","href":"/cycle",
                    "cycle":{"day":12,"phase":"FOLLICULAR","nextStart":"2026-12-14"}}
        """#
    }

    /// `heroRings` with its trailing comma, or nothing.
    static var heroRingsField: String {
        guard let count else { return "" }
        let chosen = order.prefix(count).map { "\"\($0)\"" }.joined(separator: ",")
        let choices = order.map { "\"\($0)\"" }.joined(separator: ",")
        return #""heroRings":{"chosen":[\#(chosen)],"shown":[\#(chosen)],"choices":[\#(choices)]},"#
    }
}
