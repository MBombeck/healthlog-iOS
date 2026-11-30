import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **M1 (Bughunt 3) — ladders the app does not know survive its writes.**
///
/// `PUT /api/auth/me/source-priority` replaces the stored JSON. The server
/// knows `stress`, `sleepDebt`, `hrvRmssd`, `bodyBattery`, `stressLevel`,
/// `trainingReadiness`, `acuteTrainingLoad` (and whatever comes next); the app
/// models fewer. The update path is the test case: an account whose ladders
/// were sorted on the web, edited from the iPhone.
@Suite("M1 — source priority keeps unknown ladders", .serialized, .mockURLSession)
@MainActor
struct SourcePriorityPassthroughM1Tests {
    private nonisolated static let served = #"""
    {"data":{"weight":["MANUAL","WITHINGS"],"hrvRmssd":["OURA","WHOOP"],"bodyBattery":["MANUAL","GARMIN"],
    "metricPriority":{"weight":["MANUAL","WITHINGS"],"hrvRmssd":["OURA","WHOOP"],"bodyBattery":["MANUAL","GARMIN"],
    "stress":["COMPUTED","OURA"]},
    "deviceTypePriority":{"default":["ring","watch"],"WEIGHT":["scale"]},
    "inUse":["OURA","MANUAL"]},"error":null}
    """#

    private func makeStore() -> SourcePriorityStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return SourcePriorityStore(repo: SourcePriorityRepository(api: api))
    }

    private nonisolated static func body(_ req: URLRequest) -> [String: Any]? {
        var data = req.httpBody
        if data == nil, let stream = req.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                collected.append(buffer, count: read)
            }
            data = collected
        }
        return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Loads the served ladders, then answers the PUT with `served` and hands
    /// back the body it received.
    private func put(_ action: (SourcePriorityStore) async -> Bool) async throws -> [String: Any] {
        let store = makeStore()
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.served.utf8))
        }
        await store.load()
        nonisolated(unsafe) var sent: [String: Any]?
        MockURLProtocol.install { req in
            sent = Self.body(req)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.served.utf8))
        }
        let saved = await action(store)
        #expect(saved, "save failed: \(String(describing: store.error))")
        return try #require(sent)
    }

    @Test("changing one ladder sends every unknown ladder back, flat and nested")
    func ladderEditKeepsUnknownKeys() async throws {
        let body = try await put { await $0.updateLadder(forMetric: "weight", to: ["WITHINGS", "MANUAL"]) }
        #expect(body["weight"] as? [String] == ["WITHINGS", "MANUAL"])
        #expect(body["hrvRmssd"] as? [String] == ["OURA", "WHOOP"])
        #expect(body["bodyBattery"] as? [String] == ["MANUAL", "GARMIN"])
        let nested = try #require(body["metricPriority"] as? [String: Any])
        #expect(nested["weight"] as? [String] == ["WITHINGS", "MANUAL"])
        #expect(nested["hrvRmssd"] as? [String] == ["OURA", "WHOOP"])
        #expect(nested["stress"] as? [String] == ["COMPUTED", "OURA"])
        let devices = try #require(body["deviceTypePriority"] as? [String: [String]])
        #expect(devices["default"] == ["ring", "watch"])
        // Read-only server context never goes back.
        #expect(body["inUse"] == nil)
    }

    @Test("reset only touches the ladders the app shows")
    func resetKeepsUnknownKeysAndDeviceOrder() async throws {
        let body = try await put { await $0.resetToDefaults() }
        #expect(body["weight"] as? [String] == SourcePriorityStore.defaultLadder(forMetric: "weight"))
        #expect(body["hrvRmssd"] as? [String] == ["OURA", "WHOOP"])
        let nested = try #require(body["metricPriority"] as? [String: Any])
        #expect(nested["bodyBattery"] as? [String] == ["MANUAL", "GARMIN"])
        let devices = try #require(body["deviceTypePriority"] as? [String: [String]])
        #expect(devices["WEIGHT"] == ["scale"])
    }

    @Test("a known-to-the-screen ladder without a DTO property is readable and writable")
    func stressLadderRoundTrips() throws {
        let dto = try JSONDecoder().decode(
            SourcePriorityDTO.self,
            from: Data(#"{"metricPriority":{"stress":["COMPUTED","OURA"]}}"#.utf8)
        )
        #expect(dto.ladder(forMetric: "stress") == ["COMPUTED", "OURA"])
        let next = dto.replacingLadder(forMetric: "stress", to: ["OURA", "COMPUTED"])
        #expect(next.ladder(forMetric: "stress") == ["OURA", "COMPUTED"])
    }
}

// swiftlint:enable force_unwrapping
