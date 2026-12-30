import Foundation

/// **The search over the record, for the demo and the picture walk** (dev
/// #289).
///
/// Answers `POST /api/search` the way the server does, out of the fixture
/// world itself: it reads the lists the app reads (visits, illnesses,
/// documents, vaccinations, medications), looks for the words in what each
/// entry is called, and names the entries by the same ids. A hit therefore
/// always opens the entry the lists show, whichever overlays are on.
enum SearchFixtures {
    /// Where one kind is listed, what its entries are called, their day, and
    /// the page that opens one.
    private struct Source {
        let kind: String
        let list: String
        let names: [String]
        let day: [String]
        let page: String
    }

    private static let sources = [
        Source(kind: "visit", list: "/api/encounters", names: ["reason"], day: ["occurredAt"], page: "/checkups?visit="),
        Source(kind: "condition", list: "/api/illness/episodes", names: ["label"], day: ["onsetAt"], page: "/illness/"),
        Source(
            kind: "document",
            list: "/api/documents",
            names: ["title", "filename"],
            day: ["documentDate", "createdAt"],
            page: "/documents?doc="
        ),
        Source(kind: "vaccination", list: "/api/vaccinations", names: ["vaccineName"], day: ["occurredAt"], page: "/vaccinations?dose="),
        Source(kind: "medication", list: "/api/medications", names: ["name"], day: [], page: "/medications/")
    ]

    static func response(for request: URLRequest) -> (status: Int, body: Data)? {
        guard request.httpMethod == "POST", let url = request.url, url.path == APIClient.recordSearchPath else { return nil }
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let limit = body["limit"] as? Int ?? RecordSearchRepository.firstLimit
        let words = body["q"] as? String ?? ""
        let groups = sources.compactMap { source -> [String: Any]? in
            let hits = entries(of: source, near: url).compactMap { hit(for: $0, in: source, words: words) }
            guard !hits.isEmpty else { return nil }
            return ["kind": source.kind, "hits": Array(hits.prefix(limit)), "more": hits.count > limit]
        }
        let answer: [String: Any] = ["data": ["groups": groups, "truncated": false], "error": NSNull()]
        return (200, (try? JSONSerialization.data(withJSONObject: answer)) ?? Data())
    }

    /// The entries of a list: the rows of `data`, or of every list inside it.
    private static func entries(of source: Source, near url: URL) -> [[String: Any]] {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
        components.path = source.list
        guard let listURL = components.url,
              let json = try? JSONSerialization.jsonObject(with: FixtureRouter.answer(for: URLRequest(url: listURL)).body),
              let data = (json as? [String: Any])?["data"] else { return [] }
        if let rows = data as? [[String: Any]] { return rows }
        return ((data as? [String: Any]) ?? [:])
            .sorted { $0.key < $1.key }
            .compactMap { $0.value as? [[String: Any]] }
            .flatMap(\.self)
    }

    private static func hit(for entry: [String: Any], in source: Source, words: String) -> [String: Any]? {
        guard let id = entry["id"] as? String,
              let name = source.names.lazy.compactMap({ entry[$0] as? String }).first,
              let match = name.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let day = source.day.lazy.compactMap { entry[$0] as? String }.first.map { String($0.prefix(10)) }
        let mark = [match.lowerBound.utf16Offset(in: name), match.upperBound.utf16Offset(in: name)]
        return [
            "id": "\(source.kind):\(id)",
            "kind": source.kind,
            "title": ["text": name, "marks": [mark]],
            "context": [Any](),
            "snippet": NSNull(),
            "day": day as Any? ?? NSNull(),
            "path": source.page + id,
            "source": NSNull()
        ]
    }
}
