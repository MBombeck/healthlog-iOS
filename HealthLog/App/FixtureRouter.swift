import Foundation

/// One answer of the fixture world: what a server would have sent.
struct FixtureAnswer: Sendable {
    let status: Int
    let contentType: String
    /// The whole body, or the first part of a stream that keeps running.
    let body: Data
    /// The rest of a running stream (the Coach), delivered after
    /// ``tailDelay``; `nil` for an ordinary answer.
    let tail: Data?
    let tailDelay: TimeInterval
}

/// **The fixture world's one entrance.**
///
/// Resolves a request against the overlay chain and the shared table, in
/// memory, without any network. Two callers: the UI-test protocol
/// (`HermeticURLProtocol`, Debug only) and the demonstration mode
/// (``DemoMode``), which both answer the same invented account.
enum FixtureRouter {
    static func answer(for request: URLRequest) -> FixtureAnswer {
        let path = request.url?.path ?? "/"
        let method = request.httpMethod ?? "GET"
        if FixtureSwitches.fails(path) {
            return FixtureAnswer(
                status: 500,
                contentType: "application/json",
                body: Data(#"{ "data": null, "error": "fixture" }"#.utf8),
                tail: nil,
                tailDelay: 0
            )
        }
        // The document filter contract is about *which* answer is on screen,
        // so the router needs the query, not just the path.
        let base = {
            HermeticFixtures.response(
                forPath: path,
                method: method,
                query: request.url.flatMap {
                    URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems
                } ?? []
            )
        }
        // The writable life circumstances read the request body, so they
        // answer before the Coach overlay and the path-keyed table. Then the
        // Coach, the lab markers, the timeline; the iOS 1.7 overlay answers
        // first and builds on whatever the rest of the chain would have
        // answered.
        let rest = {
            LifeFixtures.response(for: request) ?? CoachRFixtures.response(
                forPath: path,
                method: method,
                base: base
            ) ?? LabLinesFixtures.response(for: request, base: base)
                ?? TimelineFixtures.response(for: request, base: base) ?? base()
        }
        let (status, body) = SearchFixtures.response(for: request)
            ?? SleepRatingFixtures.response(for: request)
            ?? Workouts150Fixtures.response(for: request)
            ?? ImagingFixtures.response(for: request)
            ?? VisitsFixtures.response(for: request)
            ?? VaccinationsFixtures.response(for: request)
            ?? ScoresFixtures.response(for: request)
            ?? WO17Fixtures.response(for: request, base: rest) ?? rest()
        // The marketing overlay's avatar route answers PNG bytes, so the
        // header must say so.
        let contentType: String = {
            if FixtureSwitches.isMarketingOverlayActive,
               let override = MarketingFixtures.contentType(forPath: path)
            {
                return override
            }
            return "application/json"
        }()
        if let split = CoachRFixtures.split(forPath: path, method: method) {
            return FixtureAnswer(
                status: status,
                contentType: contentType,
                body: split.head,
                tail: split.tail,
                tailDelay: CoachRFixtures.tailDelay
            )
        }
        return FixtureAnswer(status: status, contentType: contentType, body: body, tail: nil, tailDelay: 0)
    }
}
