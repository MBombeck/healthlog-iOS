import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Seizures older than the diary's 90 days: a link to one still opens it
/// (the single read behind `seizures.event-read`, else the diary around its
/// day, else three years once), and the list reaches back 90 days per
/// "Load more" up to three years. Against a stubbed transport.
@Suite("Seizures older than the window", .serialized, .mockURLSession)
@MainActor
struct SeizureOlderEventsTests {
    nonisolated static let today = ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z")!

    nonisolated static func event(_ id: String, _ onset: String, note: String? = nil) -> String {
        let noteJSON = note.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","typeProfileId":null,"onsetAt":"\#(onset)","durationSec":60,"durationSource":"ESTIMATED","note":\#(noteJSON)}"#
    }

    nonisolated static func diary(_ events: [String], truncated: Bool = false) -> String {
        let summary = #"{"from":"2026-09-01T00:00:00.000Z","to":"2026-11-30T00:00:00.000Z","days":90,"seizures":1,"#
            + #""seizureDays":1,"streak":{"daysSinceLast":5,"longestFreeDays":40},"clusters":[],"niceClusterCount":0}"#
        return #"{"data":{"types":[],"settings":{"rule":{"count":2,"windowHours":24}},"events":[\#(events.joined(separator: ","))],"summary":\#(summary),"truncated":\#(truncated)},"error":null}"#
    }

    nonisolated static let recent = event("e-new", "2026-11-25T08:00:00.000Z")
    nonisolated static let old = event("e-old", "2025-03-10T20:00:00.000Z")

    private nonisolated static func reply(_ request: URLRequest, _ json: String, status: Int = 200) -> (HTTPURLResponse, Data?) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
    }

    func makeStore(eventRead: Bool = false) -> SeizuresStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.1",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("seizure-timer-\(UUID().uuidString).json")
        return SeizuresStore(
            repository: SeizuresRepository(api: api),
            timerStore: SeizureTimerStore(url: file),
            eventReadOpen: { eventRead },
            now: { Self.today }
        )
    }

    // MARK: - a) a linked seizure outside the window

    @Test("Without the key and without a day: the diary, then the last three years once; the seizure opens")
    func linkedThroughThreeYears() async throws {
        let log = SeizureRequestLog()
        MockURLProtocol.install { request in
            let read = log.record(request)
            if read.path == "/api/seizures", read.from != nil { return Self.reply(request, Self.diary([Self.recent, Self.old])) }
            return Self.reply(request, Self.diary([Self.recent]))
        }
        let store = makeStore()
        await store.resolve(eventID: "e-old")
        #expect(store.event(id: "e-old")?.onsetAt == "2025-03-10T20:00:00.000Z")
        #expect(store.notFoundIDs.isEmpty)
        #expect(store.lookingUpIDs.isEmpty)
        let reads = log.values
        #expect(reads.count == 2, "the diary, then one three-year read")
        let span = try #require(reads.last)
        #expect(span.to == Self.today)
        let spanFrom = try #require(span.from)
        let spanTo = try #require(span.to)
        let days = spanTo.timeIntervalSince(spanFrom) / 86400
        #expect(days <= 3 * 365 && days > 3 * 365 - 1, "three years, never over the server's limit")
        #expect(!reads.contains { $0.path.hasPrefix("/api/seizures/events/") }, "no single read without the key")
    }

    @Test("A link that knows the day reads only the days around it")
    func linkedAroundItsDay() async throws {
        let log = SeizureRequestLog()
        MockURLProtocol.install { request in
            let read = log.record(request)
            if read.from != nil { return Self.reply(request, Self.diary([Self.old])) }
            return Self.reply(request, Self.diary([Self.recent]))
        }
        let store = makeStore()
        let day = try #require(ISO8601DateFormatter().date(from: "2025-03-10T12:00:00Z"))
        await store.resolve(eventID: "e-old", near: day)
        #expect(store.event(id: "e-old") != nil)
        let around = try #require(log.values.last)
        #expect(log.values.count == 2)
        let aroundFrom = try #require(around.from)
        let aroundTo = try #require(around.to)
        #expect(aroundFrom < day && aroundTo > day)
        #expect(aroundTo.timeIntervalSince(aroundFrom) <= 5 * 86400)
    }

    @Test("With seizures.event-read the single read finds it; a bare or a wrapped answer both decode")
    func linkedThroughSingleRead() async {
        for wrapped in [false, true] {
            let log = SeizureRequestLog()
            MockURLProtocol.install { request in
                let read = log.record(request)
                if read.path == "/api/seizures/events/e-old" {
                    let body = wrapped ? #"{"event":\#(Self.old)}"# : Self.old
                    return Self.reply(request, #"{"data":\#(body),"error":null}"#)
                }
                return Self.reply(request, Self.diary([Self.recent]))
            }
            let store = makeStore(eventRead: true)
            await store.resolve(eventID: "e-old")
            #expect(store.event(id: "e-old") != nil, "wrapped: \(wrapped)")
            #expect(log.values.map(\.path) == ["/api/seizures", "/api/seizures/events/e-old"])
            #expect(log.values.allSatisfy { $0.from == nil }, "no window read with the key")
        }
    }

    @Test("Only when the server has it nowhere does the page say not found")
    func notFoundOnlyAfterLooking() async {
        for eventRead in [false, true] {
            MockURLProtocol.install { request in
                if request.url?.path == "/api/seizures/events/gone" {
                    return Self.reply(request, #"{"data":null,"error":"Not found"}"#, status: 404)
                }
                return Self.reply(request, Self.diary([Self.recent]))
            }
            let store = makeStore(eventRead: eventRead)
            await store.resolve(eventID: "gone")
            #expect(store.event(id: "gone") == nil)
            #expect(store.notFoundIDs == ["gone"], "key: \(eventRead)")
            #expect(store.lastError == nil, "a 404 is not a failure")
        }
    }

    @Test("A linked old seizure edits like a new one: after the write it reads back changed")
    func linkedEditRefreshes() async throws {
        let edited = SeizurePatchFlag()
        MockURLProtocol.install { request in
            let path = request.url?.path ?? ""
            if path == "/api/seizures/events/e-old", request.httpMethod == "PATCH" {
                edited.set()
                return Self.reply(request, #"{"data":\#(Self.event("e-old", "2025-03-10T20:00:00.000Z", note: "edited")),"error":null}"#)
            }
            let old = edited.value ? Self.event("e-old", "2025-03-10T20:00:00.000Z", note: "edited") : Self.old
            if request.url?.query?.contains("from=") == true { return Self.reply(request, Self.diary([old])) }
            return Self.reply(request, Self.diary([Self.recent]))
        }
        let store = makeStore()
        await store.resolve(eventID: "e-old")
        let event = try #require(store.event(id: "e-old"))
        let write = SeizureEventWrite(mode: .update, onsetAt: event.onsetAt, note: "edited")
        #expect(await store.update(id: event.id, write) != nil)
        #expect(store.event(id: "e-old")?.note == "edited")
        #expect(store.lastError == nil)
    }

    // MARK: - b) "Load more" in the list

    @Test("Load more reaches 90 days further each time, up to three years; the summary stays the window's")
    func loadOlderSteps() async throws {
        let log = SeizureRequestLog()
        MockURLProtocol.install { request in
            let read = log.record(request)
            if read.from != nil { return Self.reply(request, Self.diary([Self.old, Self.recent])) }
            return Self.reply(request, Self.diary([Self.recent]))
        }
        let store = makeStore()
        await store.load()
        #expect(store.events.map(\.id) == ["e-new"])
        #expect(store.canLoadOlder)
        await store.loadOlder()
        #expect(store.reachDays == 180)
        #expect(store.events.map(\.id) == ["e-new", "e-old"], "each seizure once, newest first")
        #expect(store.diary?.summary?.days == 90)
        let first = try #require(log.values.last)
        #expect(first.from == Self.today.addingTimeInterval(-180 * 86400))
        #expect(first.to == Self.today.addingTimeInterval(-89 * 86400), "a day of overlap, no gap")
        var steps = 1
        while store.canLoadOlder {
            await store.loadOlder()
            steps += 1
        }
        #expect(store.reachDays == 3 * 365)
        #expect(steps == 12)
        for read in log.values {
            guard let from = read.from, let to = read.to else { continue }
            #expect(to.timeIntervalSince(from) <= 3 * 365 * 86400)
        }
    }

    @Test("A fresh load keeps the reach and reads the older seizures again; sign-out resets it")
    func reachSurvivesReloadNotLogout() async {
        let log = SeizureRequestLog()
        MockURLProtocol.install { request in
            let read = log.record(request)
            if read.from != nil { return Self.reply(request, Self.diary([Self.old])) }
            return Self.reply(request, Self.diary([Self.recent]))
        }
        let store = makeStore()
        await store.load()
        await store.loadOlder()
        await store.load()
        #expect(store.events.map(\.id) == ["e-new", "e-old"])
        #expect(log.values.last?.from == Self.today.addingTimeInterval(-180 * 86400))
        store.clearOnLogout()
        #expect(store.events.isEmpty)
        #expect(store.reachDays == SeizuresStore.windowDays)
        #expect(store.olderEvents.isEmpty)
    }

    @Test("A cut-short older read shows the same note as a cut-short window")
    func olderTruncated() async {
        MockURLProtocol.install { request in
            if request.url?.query?.contains("from=") == true { return Self.reply(request, Self.diary([Self.old], truncated: true)) }
            return Self.reply(request, Self.diary([Self.recent]))
        }
        let store = makeStore()
        await store.load()
        #expect(!store.olderTruncated)
        await store.loadOlder()
        #expect(store.olderTruncated)
    }
}

/// The reads the stub saw: path and the `from`/`to` window.
private final class SeizureRequestLog: @unchecked Sendable {
    struct Read {
        let path: String
        let from: Date?
        let to: Date?
    }

    private let lock = NSLock()
    private var reads: [Read] = []

    @discardableResult
    func record(_ request: URLRequest) -> Read {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        func date(_ name: String) -> Date? {
            items.first { $0.name == name }?.value.flatMap(SeizureDateFormat.parse)
        }
        let read = Read(path: request.url?.path ?? "", from: date("from"), to: date("to"))
        lock.withLock { reads.append(read) }
        return read
    }

    var values: [Read] {
        lock.withLock { reads }
    }
}

private final class SeizurePatchFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.withLock { flag = true }
    }

    var value: Bool {
        lock.withLock { flag }
    }
}

// swiftlint:enable force_unwrapping
