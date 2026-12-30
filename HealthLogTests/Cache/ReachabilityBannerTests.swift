@testable import HealthLog
import SwiftUI
import Testing
import UIKit

/// Locks the bare structural invariants of `ReachabilityBanner`. We avoid
/// pixel snapshots (SDK-fragile across Xcode bumps); the test surface is
/// the `ReachabilityProviding` stream contract the banner consumes.
@Suite("ReachabilityBanner contract")
struct ReachabilityBannerTests {
    @Test("Constructible with a Sendable reachability provider (compile-time contract)")
    @MainActor
    func constructible() {
        // If this compiles, the public API is wired:
        let stub = StubProvider(online: true)
        _ = ReachabilityBanner(reachability: stub)
    }

    @Test("Stub stream yields exactly one value then finishes")
    func stubStreamShape() async {
        let stub = StubProvider(online: false)
        var values: [Bool] = []
        for await v in await stub.isOnlineStream {
            values.append(v)
        }
        #expect(values == [false])
    }

    @Test("isCurrentlyOnline reflects construction value")
    func currentlyOnlineMatches() async {
        let online = StubProvider(online: true)
        let offline = StubProvider(online: false)
        #expect(await online.isCurrentlyOnline())
        #expect(await !(offline.isCurrentlyOnline()))
    }

    /// The banner is empty while the phone is online. Its reads once hung on
    /// that empty view and never started, so nobody ever saw it.
    @Test("Offline shows the banner on a real screen, and it leaves on its own")
    @MainActor
    func appearsAndLeaves() async throws {
        let seen = Changes()
        let window = try Self.window(ReachabilityBanner(
            reachability: StubProvider(online: false),
            wait: { _ in },
            onChange: { seen.values.append($0) }
        ))
        defer { window.isHidden = true }
        #expect(await eventually { seen.values == [true, false] })
    }

    /// Offline first, online only once the banner took it and waits: sent
    /// together, SwiftUI may fold both into no change at all, and the test
    /// would pass without any grace.
    @Test("A gap shorter than the grace is not worth a word")
    @MainActor
    func shortGapStaysQuiet() async throws {
        let seen = Changes()
        let waits = Waits()
        let (stream, line) = AsyncStream.makeStream(of: Bool.self)
        let window = try Self.window(ReachabilityBanner(
            reachability: LineProvider(isOnlineStream: stream),
            wait: { try await waits.wait($0) },
            onChange: { seen.values.append($0) }
        ))
        defer { window.isHidden = true }
        line.yield(false)
        #expect(await eventually { waits.asked == [ReachabilityBanner.grace] })
        line.yield(true)
        #expect(await eventually { waits.cutOff == 1 })
        #expect(await stays { seen.values.isEmpty })
        #expect(waits.asked == [ReachabilityBanner.grace])
    }

    /// Waits that only end when they are cut off.
    @MainActor
    private final class Waits {
        private(set) var asked: [Duration] = []
        private(set) var cutOff = 0

        func wait(_ duration: Duration) async throws {
            asked.append(duration)
            do {
                try await Task.sleep(for: .seconds(3600))
            } catch {
                cutOff += 1
                throw error
            }
        }
    }

    @MainActor
    private final class Changes {
        var values: [Bool] = []
    }

    @MainActor
    private static func window(_ banner: ReachabilityBanner) throws -> UIWindow {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "the test host has no window scene"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: banner)
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private struct LineProvider: ReachabilityProviding {
        let isOnlineStream: AsyncStream<Bool>

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }

    private final class StubProvider: ReachabilityProviding, @unchecked Sendable {
        let online: Bool
        init(online: Bool) {
            self.online = online
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { c in c.yield(online)
                    c.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }
}
