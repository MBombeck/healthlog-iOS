import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **M2 (Bughunt 3) — target bands: `effective` and the way back to default.**
///
/// `GET /api/user/thresholds` sends one `EffectiveRange` per metric,
/// `{ range, isOverride, default, bounds }` with `TrafficRange` bands
/// (`src/lib/analytics/effective-range.ts`), and the route has a per-metric
/// `DELETE ?metric=` that removes an override.
@Suite("M2 — effective thresholds decode, reset reaches the server", .serialized, .mockURLSession)
@MainActor
struct UserThresholdsEffectiveM2Tests {
    /// Verbatim server shape: WEIGHT overridden, PULSE on the default.
    nonisolated static let served = """
    {"data":{"effective":{\
    "WEIGHT":{"range":{"greenMin":70,"greenMax":80,"orangeMin":68.5,"orangeMax":81.5},"isOverride":true,\
    "default":{"greenMin":60,"greenMax":75,"orangeMin":55,"orangeMax":80},"bounds":{"min":30,"max":300,"unit":"kg"}},\
    "PULSE":{"range":{"greenMin":60,"greenMax":100,"orangeMin":50,"orangeMax":110},"isOverride":false,\
    "default":{"greenMin":60,"greenMax":100,"orangeMin":50,"orangeMax":110},"bounds":{"min":30,"max":220,"unit":"bpm"}},\
    "BODY_FAT":{"range":null,"isOverride":false,"default":null,"bounds":{"min":3,"max":60,"unit":"%"}}},\
    "overrides":{"WEIGHT":{"min":70,"max":80}}},"error":null}
    """

    private func makeStore() throws -> UserThresholdsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return try UserThresholdsStore(repo: UserThresholdsRepository(api: api, outbox: OutboxQueue(inMemory: true)))
    }

    @Test("effective reads the green band of every entry the server resolved")
    func effectiveDecodes() throws {
        let dto = try JSONDecoder().decode(
            APIEnvelopeProbe<UserThresholdsResponseDTO>.self, from: Data(Self.served.utf8)
        ).data
        #expect(dto.effective["WEIGHT"] == ThresholdRange(min: 70, max: 80))
        #expect(dto.effective["PULSE"] == ThresholdRange(min: 60, max: 100))
        // No band at all (no profile for it): no entry, and the map survives.
        #expect(dto.effective["BODY_FAT"] == nil)
        #expect(dto.overrides["WEIGHT"] == ThresholdRange(min: 70, max: 80))
    }

    @Test("a metric without an override opens on the server's band")
    func editorSeedsFromEffective() async throws {
        let store = try makeStore()
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.served.utf8))
        }
        await store.load()
        #expect(store.band(for: .pulse) == ThresholdRange(min: 60, max: 100))
    }

    @Test("reset sends DELETE ?metric= and shows the default band again")
    func resetDeletesOneMetric() async throws {
        let store = try makeStore()
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.served.utf8))
        }
        await store.load()
        nonisolated(unsafe) var method: String?
        nonisolated(unsafe) var query: String?
        MockURLProtocol.install { req in
            method = req.httpMethod
            query = req.url?.query
            let echo = #"{"data":{"overrides":{}},"error":null}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(echo.utf8))
        }
        let ok = await store.resetThreshold(.weight)
        #expect(ok)
        #expect(method == "DELETE")
        #expect(query == "metric=WEIGHT")
        #expect(store.overrides["WEIGHT"] == nil)
        #expect(store.band(for: .weight) == ThresholdRange(min: 60, max: 75))
    }
}

/// `{ data, error }` envelope for a direct decode in this suite.
private struct APIEnvelopeProbe<T: Decodable>: Decodable {
    let data: T
}

// swiftlint:enable force_unwrapping
