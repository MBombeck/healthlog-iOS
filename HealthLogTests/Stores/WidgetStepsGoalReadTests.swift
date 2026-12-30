#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// #379: the goal of the steps ring is read for a widget alone, so a
    /// phone without one asks the server for nothing at launch.
    @MainActor
    @Suite("Widget steps: the goal is read only for a placed widget", .serialized, .mockURLSession)
    struct WidgetStepsGoalReadTests {
        private static let environment = AppEnvironment(
            // swiftlint:disable:next force_unwrapping
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app", appVersion: "1.0", buildNumber: "1"
        )

        private final class Paths: @unchecked Sendable {
            private let lock = NSLock()
            private var seen: [String] = []

            func add(_ path: String) {
                lock.withLock { seen.append(path) }
            }

            var all: [String] {
                lock.withLock { seen }
            }
        }

        @Test("no widget, no request; a widget, one", arguments: [false, true])
        func goalRead(isPlaced: Bool) async throws {
            let paths = Paths()
            MockURLProtocol.install { request in
                paths.add(request.url?.path ?? "")
                return (HTTPURLResponse(), Data(#"{"data":{},"error":null}"#.utf8))
            }
            let environment = Self.environment
            let api = APIClient(environment: environment, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let outbox = try OutboxQueue(inMemory: true)
            let thresholds = UserThresholdsStore(repo: UserThresholdsRepository(api: api, outbox: outbox))
            let measurements = MeasurementsStore(repo: MeasurementsRepository(api: api, outbox: outbox))
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("steps-\(UUID().uuidString).json")
            let (asked, question) = AsyncStream<Void>.makeStream()
            AppContainer.wireStepsWidgetSnapshot(
                writer: WidgetSnapshotWriter(
                    store: WidgetSnapshotStore(url: file), reloader: WidgetTimelineReloader(reload: { _ in }, reloadAll: {})
                ),
                measurementsStore: measurements,
                thresholdsStore: thresholds,
                showsSteps: {
                    question.yield()
                    return isPlaced
                }
            )
            measurements.onSeriesBackedDidChange?()
            for await _ in asked {
                break
            }
            for _ in 0 ..< (isPlaced ? 400 : 20) where paths.all.isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(paths.all == (isPlaced ? ["/api/user/thresholds"] : []))
        }
    }

#endif
