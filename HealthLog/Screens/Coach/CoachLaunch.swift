import Foundation

/// One tap that opens the coach: its opener for the field and what the first
/// answer may look at. Every tap is a launch of its own, so a card asks the
/// coach that already stands beside the page, too.
struct CoachLaunch: Identifiable {
    let id = UUID()
    var seed: String?
    var scope: CoachLaunchScope?

    init(seed: String? = nil, scope: CoachLaunchScope? = nil) {
        self.seed = seed
        self.scope = scope
    }

    /// A link asks for the coach and nothing in particular. One that is open
    /// stays as it is: a launch of its own would close the sheet, stop the
    /// answer and drop what is typed.
    static func fromLink(open: CoachLaunch?) -> CoachLaunch {
        open ?? CoachLaunch()
    }

    /// The question of a correlation card about both of its metrics.
    init(_ pair: CorrelationPair) {
        self.init(seed: pair.coachSeed, scope: pair.coachLaunchScope)
    }
}
