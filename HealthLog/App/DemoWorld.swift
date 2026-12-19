import Foundation

/// **What a person changes inside the demonstration, for the rest of it.**
///
/// The fixture world answers every read from fixed tables. Without this
/// layer a reading the reviewer logs, a mood, a taken dose or a symptom
/// would be answered "saved" and then be gone on the next refresh, which
/// reads as a bug. `DemoWorld` keeps those writes in memory for the
/// session: a write changes its state, and the reads that list the same
/// things (the measurement lists and series, mood entries, today's doses,
/// the medication list, the start page's dose count, symptoms) answer with
/// it. Ending the demo discards it (``reset()``); nothing is ever written to
/// disk or sent anywhere.
///
/// Every value is JSON as the server would send it, kept as
/// `JSONSerialization` objects, so the app decodes it with its own types.
final class DemoWorld: @unchecked Sendable {
    static let shared = DemoWorld()

    typealias Object = [String: Any]

    struct State {
        var counter = 0
        var measurements: [Object] = []
        var measurementEdits: [String: Object] = [:]
        var deletedMeasurements: Set<String> = []
        var moods: [Object] = []
        var moodEdits: [String: Object] = [:]
        var deletedMoods: Set<String> = []
        /// Slot takes and skips, keyed by ``slotKey(medicationID:at:)``.
        var slotIntakes: [String: Object] = [:]
        /// Answers to a fixture dose row, keyed by the row's id.
        var rowIntakes: [String: Object] = [:]
        /// Doses on no slot (an extra or ad hoc take).
        var extraIntakes: [Object] = []
        var medications: [Object] = []
        var medicationEdits: [String: Object] = [:]
        var deletedMedications: Set<String> = []
        var symptoms: [Object] = []
        var symptomEdits: [String: Object] = [:]
        var deletedSymptoms: Set<String> = []
        /// Start-page asks set aside ("Later"), by their dismiss key.
        var dismissedAsks: Set<String> = []
        /// Nights rated in the session, by wake day (#236).
        var sleepRatings: [String: Int] = [:]
    }

    private let lock = NSLock()
    private var state = State()

    /// Reads and changes the state under the lock.
    func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    /// Forgets every change: the demo starts and ends on the fixture world.
    func reset() {
        withState { $0 = State() }
    }

    /// A new id for something the person created.
    func nextID(_ prefix: String) -> String {
        withState { state in
            state.counter += 1
            return "demo-\(prefix)-\(state.counter)"
        }
    }

    // MARK: - Entry points

    /// The answer to a write the demo keeps, or `nil` for the fixtures.
    func answerWrite(_ request: URLRequest) -> DemoMode.Answer? {
        guard let method = request.httpMethod?.uppercased(), method != "GET",
              let path = request.url?.path else { return nil }
        let body = (request.httpBody.flatMap(Self.parse) as? Object) ?? [:]
        let parts = path.split(separator: "/").map(String.init)
        return measurementWrite(method: method, parts: parts, body: body)
            ?? moodWrite(method: method, parts: parts, body: body)
            ?? intakeWrite(method: method, parts: parts, body: body)
            ?? medicationWrite(method: method, parts: parts, body: body)
            ?? symptomWrite(method: method, parts: parts, body: body)
            ?? digestWrite(method: method, path: path, body: body)
            ?? sleepRatingWrite(method: method, path: path, body: body)
            ?? briefingWrite(method: method, path: path)
    }

    /// A read with the session's changes worked in, or the fixture answer
    /// as it is.
    func patchRead(_ request: URLRequest, _ answer: DemoMode.Answer) -> DemoMode.Answer {
        guard request.httpMethod?.uppercased() ?? "GET" == "GET", let url = request.url else { return answer }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let replaced = DemoWorld.ownRead(path: url.path, query: query) { return replaced }
        guard (200 ..< 300).contains(answer.status), let json = Self.parse(answer.body) else { return answer }
        guard let patcher = patcher(for: url.path, query: query) else { return answer }
        let patched = Self.envelopeMap(json, patcher)
        guard let data = Self.serialize(patched) else { return answer }
        return DemoMode.Answer(status: answer.status, contentType: answer.contentType, body: data)
    }

    /// The read a path names, with the session's changes.
    private func patcher(for path: String, query: [URLQueryItem]) -> ((Any) -> Any)? {
        let exact: [String: (Any) -> Any] = [
            "/api/measurements": { self.patchMeasurementList($0, query: query) },
            "/api/measurements/series": { self.patchSeries($0) },
            "/api/mood-entries": { self.patchMoodList($0) },
            "/api/daily/digest": { self.patchSleepAsk(self.patchDigest($0)) },
            "/api/sleep/night": { self.patchSleepNight($0) },
            "/api/medications/intake": { self.patchTodayIntakes($0) },
            "/api/medications": { self.patchMedicationList($0) }
        ]
        if let patch = exact[path] { return patch }
        if path.hasPrefix("/api/dashboard/summary") { return { self.patchSummary($0) } }
        if let id = Self.singleMedicationID(path) { return { self.patchSingleMedication($0, id: id) } }
        return nil
    }

    // MARK: - JSON

    static func parse(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func serialize(_ value: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(value) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value)
    }

    /// Applies `transform` inside a `{data, error}` envelope, or to the
    /// bare value.
    static func envelopeMap(_ json: Any, _ transform: (Any) -> Any) -> Any {
        if var envelope = json as? Object, let inner = envelope["data"], !(inner is NSNull) {
            envelope["data"] = transform(inner)
            return envelope
        }
        return transform(json)
    }

    static func answer(_ value: Any, status: Int = 200) -> DemoMode.Answer {
        DemoMode.Answer(status: status, contentType: "application/json", body: serialize(value) ?? Data("{}".utf8))
    }

    static func ok() -> DemoMode.Answer {
        answer(["ok": true])
    }

    // MARK: - Dates

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? fractional.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(fractional)
    }

    /// One slot of one medication, to the minute.
    static func slotKey(medicationID: String, at date: Date) -> String {
        "\(medicationID)|\(Int(date.timeIntervalSince1970 / 60))"
    }

    static func singleMedicationID(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == "api", parts[1] == "medications",
              parts[2] != "intake", parts[2] != "layout", parts[2] != "compliance" else { return nil }
        return parts[2]
    }
}
