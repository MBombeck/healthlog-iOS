import Foundation
import Synchronization
import Testing
import zlib
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// #301: the two batch routes take gzip from server 1.51.0 on.
@Suite("Batch gzip (#301)", .serialized, .mockURLSession)
struct BatchBodyGzipTests {
    // swiftlint:disable force_unwrapping

    private static func entries(_ count: Int) -> [HealthKitBatchEntryDTO] {
        (0 ..< count).map { index in
            HealthKitBatchEntryDTO(
                hkIdentifier: "HKQuantityTypeIdentifierHeartRate",
                value: Double(60 + index % 40),
                unit: "bpm",
                startDate: Date(timeIntervalSince1970: 1_790_000_000 + Double(index)),
                endDate: Date(timeIntervalSince1970: 1_790_000_000 + Double(index)),
                externalId: "row-\(index)",
                externalSourceVersion: "Watch7,1",
                deviceType: .watch
            )
        }
    }

    private static func body(_ count: Int) throws -> Data {
        try JSONEncoder.hlBatch.encode(HealthKitBatchPayload(entries: entries(count)))
    }

    static func gunzip(_ data: Data, capacity: Int) -> Data? {
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data(count: capacity)
        let status = data.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(capacity)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        output.count = Int(stream.total_out)
        return output
    }

    // MARK: - The body

    @Test("what is packed unpacks to the same bytes, and the same batch packs to the same bytes")
    func roundTripAndDeterministic() throws {
        let plain = try Self.body(500)
        let packed = try #require(BatchBodyGzip.compressed(plain))
        #expect(packed.count * 4 < plain.count)
        #expect(Self.gunzip(packed, capacity: plain.count) == plain)
        // A second encode of the same rows, as the uploader does for a resend.
        for _ in 0 ..< 20 {
            #expect(try BatchBodyGzip.compressed(Self.body(500)) == packed)
        }
        // Bytes 4 to 7 of a gzip header are the time.
        #expect(packed.dropFirst(4).prefix(4).allSatisfy { $0 == 0 })
    }

    @Test("nothing to gain, nothing packed")
    func incompressible() {
        var generator = SystemRandomNumberGenerator()
        let noise = Data((0 ..< 20000).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        #expect(BatchBodyGzip.compressed(noise) == nil)
        #expect(BatchBodyGzip.compressed(Data()) == nil)
    }

    // MARK: - The gate

    @Test("only the two routes, from 16 KB on, and only with the key")
    func gate() throws {
        try Self.withDefaults(capable: true) { on in
            #expect(BatchBodyGzip.applies(method: .post, path: "/api/measurements/batch", byteCount: 16384, defaults: on))
            #expect(BatchBodyGzip.applies(method: .post, path: "/api/workouts/batch", byteCount: 16384, defaults: on))
            #expect(!BatchBodyGzip.applies(method: .post, path: "/api/measurements/batch", byteCount: 16383, defaults: on))
            #expect(!BatchBodyGzip.applies(method: .post, path: "/api/measurements", byteCount: 90000, defaults: on))
            #expect(!BatchBodyGzip.applies(method: .delete, path: "/api/measurements/batch", byteCount: 90000, defaults: on))
        }
        try Self.withDefaults(capable: false) { off in
            #expect(!BatchBodyGzip.applies(method: .post, path: "/api/measurements/batch", byteCount: 90000, defaults: off))
        }
    }

    @Test("a 413 and a read batch are never answered with a plain resend")
    func refusal() {
        #expect(BatchBodyGzip.refusesEncoding(status: 415, errorCode: nil))
        #expect(BatchBodyGzip.refusesEncoding(status: 400, errorCode: nil))
        #expect(BatchBodyGzip.refusesEncoding(status: 400, errorCode: "batch.gzip_invalid"))
        #expect(!BatchBodyGzip.refusesEncoding(status: 413, errorCode: nil))
        #expect(!BatchBodyGzip.refusesEncoding(status: 413, errorCode: "workout.batch.payload_too_large"))
        #expect(!BatchBodyGzip.refusesEncoding(status: 400, errorCode: "workout.batch.invalid"))
        #expect(!BatchBodyGzip.refusesEncoding(status: 422, errorCode: "measurement.batch.invalid"))
        #expect(!BatchBodyGzip.refusesEncoding(status: 200, errorCode: nil))
    }

    // MARK: - On the wire

    private struct Sent: Equatable {
        let encoding: String?
        let key: String?
    }

    /// Sends one full page and answers each attempt with the next status.
    private static func send(capable: Bool, answers: [(Int, String)]) async throws -> (sent: [Sent], failure: HLError?) {
        let suite = "gzip-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if capable {
            defaults.set([BatchBodyGzip.capability], forKey: KnownServerVersion.capabilitiesDefaultsKey)
        }
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.3",
            buildNumber: "1"
        )
        let api = APIClient(environment: environment, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        await api.useBatchGzipDefaults(suiteName: suite)
        let log = Mutex<[Sent]>([])
        MockURLProtocol.install { request in
            let index = log.withLock { sent in
                sent.append(Sent(
                    encoding: request.value(forHTTPHeaderField: "Content-Encoding"),
                    key: request.value(forHTTPHeaderField: "Idempotency-Key")
                ))
                return sent.count - 1
            }
            let (status, json) = answers[min(index, answers.count - 1)]
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(json.utf8))
        }
        let request: APIRequest<HealthKitBatchResponseDTO> = try .post(
            "/api/measurements/batch",
            body: HealthKitBatchPayload(entries: entries(500)),
            encoder: .hlBatch,
            maxRetries: 0
        )
        var failure: HLError?
        do {
            _ = try await api.send(request)
        } catch {
            failure = error as? HLError
        }
        return (log.withLock { $0 }, failure)
    }

    private static let accepted = #"{"data":{"processed":0,"inserted":0,"duplicates":0,"skipped":[],"entries":[]},"error":null}"#

    @Test("compressed with the key, plain without it")
    func wire() async throws {
        let on = try await Self.send(capable: true, answers: [(200, Self.accepted)])
        #expect(on.sent.map(\.encoding) == ["gzip"])
        #expect(on.failure == nil)
        let off = try await Self.send(capable: false, answers: [(200, Self.accepted)])
        #expect(off.sent.map(\.encoding) == [nil])
    }

    @Test("an encoding nobody can read goes out plain once, under the same key")
    func plainResend() async throws {
        let result = try await Self.send(
            capable: true,
            answers: [(400, #"{"data":null,"error":"Invalid JSON body"}"#), (200, Self.accepted)]
        )
        #expect(result.sent.map(\.encoding) == ["gzip", nil])
        #expect(Set(result.sent.map(\.key)).count == 1)
        #expect(result.failure == nil)
    }

    @Test("too large stays too large")
    func tooLarge() async throws {
        let result = try await Self.send(capable: true, answers: [(413, #"{"data":null,"error":"too large"}"#)])
        #expect(result.sent.map(\.encoding) == ["gzip"])
        guard case .server(status: 413, _, _)? = result.failure else {
            Issue.record("expected a 413, got \(String(describing: result.failure))")
            return
        }
    }

    private static func withDefaults(capable: Bool, _ body: (UserDefaults) throws -> Void) throws {
        let suite = "gzip-gate-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if capable {
            defaults.set([BatchBodyGzip.capability], forKey: KnownServerVersion.capabilitiesDefaultsKey)
        }
        try body(defaults)
    }

    // swiftlint:enable force_unwrapping
}

private extension APIClient {
    func useBatchGzipDefaults(suiteName: String) {
        batchGzip.defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }
}
