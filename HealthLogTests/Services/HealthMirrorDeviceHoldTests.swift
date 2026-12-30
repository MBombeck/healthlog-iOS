#if canImport(HealthKit)
    import Foundation
    @testable import HealthLog
    import Testing

    /// A new phone is no phone without copies: for a week nothing from before
    /// it is written into an Apple Health that may still be filling up.
    @Suite("Mirror to Apple Health on a new phone")
    struct HealthMirrorDeviceHoldTests {
        private static let now = Date(timeIntervalSince1970: 1_798_113_600)
        private static let day: TimeInterval = 86400

        private struct Marker: KeychainStoring {
            var read: KeychainRead
            var date: Date?
            func setString(_: String, forKey _: String) throws {}
            func getString(forKey _: String) -> String? {
                nil
            }

            func setData(_: Data, forKey _: String) throws {}
            func getData(forKey _: String) -> Data? {
                nil
            }

            func remove(forKey _: String) throws {}
            func removeAll() throws {}
            func readData(forKey _: String) -> KeychainRead {
                read
            }

            func creationDate(forKey _: String) -> Date? {
                date
            }
        }

        private func hold(_ read: KeychainRead = .found(Data("m".utf8)), since days: Double?) -> HealthMirrorDeviceHold {
            HealthMirrorDeviceHold(
                keychain: Marker(read: read, date: days.map { Self.now.addingTimeInterval(-$0 * Self.day) }), now: Self.now
            )
        }

        private func weight(daysAgo: Double) -> HealthLog.Measurement {
            .init(id: "w", kind: .weight, recordedAt: Self.now.addingTimeInterval(-daysAgo * Self.day), value: .scalar(80), source: .manual)
        }

        @Test("two days in: what is older than the phone waits, what came since goes over")
        func twoDaysIn() {
            let hold = hold(since: 2)
            #expect(!hold.isOver)
            #expect(!hold.releases(weight(daysAgo: 30)))
            #expect(!hold.releases(weight(daysAgo: 2.1)))
            #expect(hold.releases(weight(daysAgo: 1.9)))
        }

        @Test("after a week, on a phone long in use and without a launch nothing waits")
        func over() {
            #expect(hold(since: 7.01).isOver)
            #expect(hold(since: 400).isOver)
            #expect(hold(.missing, since: nil).isOver)
            #expect(hold(since: -3).isOver, "a clock that was set back")
        }

        @Test("not knowing is a reason to wait")
        func unknown() {
            #expect(!hold(.unavailable(-25308), since: nil).releases(weight(daysAgo: 0)))
            #expect(!hold(since: nil).releases(weight(daysAgo: 0)))
        }

        @Test("the keychain dates the marker from its first writing, whatever is written after")
        func creationDate() async throws {
            let store = KeychainStore(service: "dev.healthlog.tests.hold.\(UUID().uuidString)")
            defer { try? store.removeAll() }
            #expect(store.creationDate(forKey: "marker") == nil)
            try store.setString("a", forKey: "marker")
            let first = try #require(store.creationDate(forKey: "marker"))
            #expect(abs(first.timeIntervalSinceNow) < 60)
            try await Task.sleep(for: .seconds(1.2))
            try store.setString("b", forKey: "marker")
            #expect(store.creationDate(forKey: "marker") == first)
        }
    }
#endif
