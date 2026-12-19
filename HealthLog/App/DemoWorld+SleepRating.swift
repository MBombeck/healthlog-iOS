import Foundation

/// The own night rating in the demo (#236): a rating made in it holds
/// for the session, on the night and on the start page's ask.
extension DemoWorld {
    /// `PUT /api/sleep/rating`: kept for the session, `201` for a first
    /// rating of the night and `200` for a replaced one, as the server does.
    func sleepRatingWrite(method: String, path: String, body: Object) -> DemoMode.Answer? {
        guard method == "PUT", path == "/api/sleep/rating",
              let date = body["date"] as? String, let rating = body["rating"] as? Int, (1 ... 5).contains(rating) else { return nil }
        let replaced = withState { state in
            let had = state.sleepRatings[date] != nil
                || SleepRatingFixtures.dayOffset(of: date) == SleepRatingFixtures.ratedDayOffset
            state.sleepRatings[date] = rating
            return had
        }
        return Self.answer(["data": ["date": date, "rating": rating], "error": NSNull()], status: replaced ? 200 : 201)
    }

    /// A night read with the rating made in the session.
    func patchSleepNight(_ json: Any) -> Any {
        guard var night = json as? Object, let key = night["night"] as? String,
              let rating = withState({ $0.sleepRatings[key] }) else { return json }
        night["rating"] = rating
        return night
    }

    /// Last night's ask goes once the night was rated in the session.
    func patchSleepAsk(_ json: Any) -> Any {
        guard var digest = json as? Object, let asks = digest["asks"] as? [Object] else { return json }
        let rated = withState { Set($0.sleepRatings.keys) }
        digest["asks"] = asks.filter { ask in
            guard ask["kind"] as? String == "sleep_rating", let key = ask["itemKey"] as? String else { return true }
            return !rated.contains(String(key.dropFirst("sleep_rating:".count)))
        }
        return digest
    }
}
