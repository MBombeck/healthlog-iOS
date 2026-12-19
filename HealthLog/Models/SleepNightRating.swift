import Foundation

/// The five levels of the person's own rating of a night (server 1.51, dev
/// #236, feature `sleep.night-rating`): the quality item of the Consensus
/// Sleep Diary. The raw value is the wire value of `rating` on
/// `GET /api/sleep/night` and of `PUT /api/sleep/rating`.
public enum SleepRatingLevel: Int, CaseIterable, Sendable, Identifiable {
    case veryPoor = 1
    case poor = 2
    case fair = 3
    case good = 4
    case veryGood = 5

    public var id: Int {
        rawValue
    }

    /// The five levels as every surface lists them: best on the left, as
    /// the web (`SLEEP_RATING_LEVELS`) and the mood scale do.
    public static let shownOrder: [SleepRatingLevel] = allCases.reversed()

    /// The level's name, worded as on the web (`insights.sleep.rating.level*`).
    /// It is the face's accessible name; the face itself carries no word.
    public var label: String {
        switch self {
        case .veryGood: String(localized: "sleep.rating.level5", comment: "Own sleep rating level 5, web wording")
        case .good: String(localized: "sleep.rating.level4", comment: "Own sleep rating level 4, web wording")
        case .fair: String(localized: "sleep.rating.level3", comment: "Own sleep rating level 3, web wording")
        case .poor: String(localized: "sleep.rating.level2", comment: "Own sleep rating level 2, web wording")
        case .veryPoor: String(localized: "sleep.rating.level1", comment: "Own sleep rating level 1, web wording")
        }
    }
}

/// What `PUT /api/sleep/rating` answered for a rating that landed.
public enum SleepRatingSaveOutcome: Equatable, Sendable {
    /// `201`: the night had no rating; it has one now.
    case created
    /// `200`: the night's rating was replaced.
    case replaced
}

/// Why a rating did not land, in the words the picker shows under the faces.
public enum SleepRatingSaveFailure: Equatable, Sendable {
    /// `422 sleep.rating.future_night`: the night lies after today in the
    /// profile zone. The picker cannot name such a night; a clock that ran
    /// ahead of the server's day can.
    case futureNight
    /// Anything else: offline, a refusal, a server fault.
    case other

    public static let futureNightCode = "sleep.rating.future_night"

    public init(_ error: Error) {
        switch error {
        case let HLError.server(422, code?, _) where code == Self.futureNightCode:
            self = .futureNight
        case let HLError.refusedWithReason(code, _) where code == Self.futureNightCode:
            self = .futureNight
        default:
            self = .other
        }
    }

    /// The one line under the faces.
    public var message: String {
        switch self {
        case .futureNight:
            String(localized: "sleep.rating.error.futureNight", comment: "Own sleep rating: the night lies ahead and cannot be rated yet")
        case .other:
            String(localized: "sleep.rating.error.saveFailed", comment: "Own sleep rating: the rating could not be saved")
        }
    }
}

/// The `PUT /api/sleep/rating` body: the night's wake day and its level.
struct SleepRatingBody: Encodable, Sendable {
    let date: String
    let rating: Int
}
