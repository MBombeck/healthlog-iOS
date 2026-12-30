import Foundation
import Testing

/// **First watch-target tests.**
///
/// `WatchSnapshotStore` is the watch app ⇄ complication bridge: the watch app
/// writes the phone-pushed `WatchSnapshot` into a file the complication's
/// `TimelineProvider` reads (offline-safe, no WatchConnectivity round-trip). It
/// shipped with ZERO automated tests. These exercise the store's real contract
/// through its injectable `url` seam (the production default is the per-device
/// App-Group container, unavailable in a test): encode/decode round-trip, the
/// logout `clear()` wipe (Privacy H4), and safe behaviour on a corrupt blob /
/// absent container.
@Suite("WatchSnapshotStore")
struct WatchSnapshotStoreTests {
    /// A rich, fully-populated snapshot. All dates are on exact second
    /// boundaries so the store's `.iso8601` (second-precision) encoding
    /// round-trips them byte-exactly and `Equatable` holds.
    private func makeSnapshot() -> WatchSnapshot {
        let t = Date(timeIntervalSince1970: 1_733_400_000)
        return WatchSnapshot(
            doses: [
                .init(
                    id: "synth:1",
                    medicationName: "Vitamin D",
                    doseText: "1000 IE",
                    scheduledAt: t,
                    isTaken: false,
                    isActionable: true,
                    isInjection: false
                )
            ],
            scheduledCount: 2,
            takenCount: 1,
            recentMoodScore: 4,
            moodCountToday: 1,
            signedIn: true,
            healthScore: .init(score: 82, band: "green"),
            latestMeasurement: .init(
                kindRaw: "weight",
                title: "Weight",
                formattedValue: "72.4",
                unit: "kg",
                symbol: "scalemass",
                recordedAt: t
            ),
            generatedAt: t
        )
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-snapshot-\(UUID().uuidString).json")
    }

    @Test("write → read round-trips the full snapshot")
    func writeThenReadRoundTrips() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WatchSnapshotStore(url: url)
        let snapshot = makeSnapshot()

        store.write(snapshot)
        let read = store.read()

        #expect(read == snapshot)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let values = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values?.isExcludedFromBackup == true)
    }

    @Test("clear() removes the at-rest file and a subsequent read is nil (Privacy H4)")
    func clearRemovesFileAndReadReturnsNil() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WatchSnapshotStore(url: url)

        store.write(makeSnapshot())
        #expect(FileManager.default.fileExists(atPath: url.path))

        store.clear()

        #expect(store.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("clear() is idempotent — a missing file is a safe no-op")
    func clearIsIdempotentWhenNoFile() {
        let url = tempURL()
        let store = WatchSnapshotStore(url: url)
        // No prior write. Clearing twice must not throw / crash.
        store.clear()
        store.clear()
        #expect(store.read() == nil)
    }

    @Test("read() returns nil (safe empty state) for a corrupt payload")
    func readReturnsNilForCorruptPayload() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try? Data("not-json-{".utf8).write(to: url)

        let store = WatchSnapshotStore(url: url)
        // A garbage file must decode to nil so the complication falls back to
        // its placeholder glance rather than the store trapping.
        #expect(store.read() == nil)
    }

    @Test("a nil container URL makes write / read / clear safe no-ops")
    func nilURLIsSafeNoOp() {
        let store = WatchSnapshotStore(url: nil)
        store.write(makeSnapshot())
        store.clear()
        #expect(store.read() == nil)
    }

    // MARK: - The person's zone (HealthLog #2279)

    private func snapshot(zone: String?) -> WatchSnapshot {
        WatchSnapshot(
            doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true,
            generatedAt: Date(timeIntervalSince1970: 1_733_400_000), timeZoneIdentifier: zone
        )
    }

    @Test("the profile's zone comes with the snapshot and leaves with the account")
    func personZone() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let zone = WatchPersonZone { nil }
        let store = WatchSnapshotStore(url: url, personZone: zone)
        store.write(snapshot(zone: "Asia/Tokyo"))
        #expect(zone.current?.identifier == "Asia/Tokyo")

        // Another process, such as the complication, learns it by reading.
        let elsewhere = WatchPersonZone { WatchSnapshotStore(url: url, personZone: nil).read()?.timeZoneIdentifier }
        #expect(elsewhere.current?.identifier == "Asia/Tokyo")

        store.clear()
        #expect(zone.current == nil)
    }

    @Test("a snapshot of an older phone build still reads, and the wrist keeps its own clock")
    func withoutZone() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"doses":[],"scheduledCount":3,"takenCount":1,"moodCountToday":0,"signedIn":true,"generatedAt":"2026-12-01T08:00:00Z"}"#
        try Data(old.utf8).write(to: url)
        let zone = WatchPersonZone { "Asia/Tokyo" }
        let read = try #require(WatchSnapshotStore(url: url, personZone: zone).read())
        #expect(read.scheduledCount == 3)
        #expect(read.timeZoneIdentifier == nil)
        #expect(zone.current == nil)
    }

    @Test("a new zone draws every widget again, the same one none")
    func reloads() {
        let berlin = snapshot(zone: "Europe/Berlin")
        #expect(WatchWidgetReload.kinds(from: berlin, to: snapshot(zone: "Asia/Tokyo")) == WatchWidgetKind.all)
        #expect(WatchWidgetReload.kinds(from: berlin, to: berlin).isEmpty)
    }

    @Test("a dose is named by the clock of the profile")
    func doseTime() throws {
        let slot = Date(timeIntervalSince1970: 1_733_400_000) // 12:00 UTC
        let times = try ["Asia/Tokyo", "Europe/Berlin"].map { name in
            let zone = try #require(TimeZone(identifier: name))
            return PersonZone.$pinned.withValue(zone) {
                WatchValueDate.text(slot, at: slot, locale: Locale(identifier: "de_DE"))
            }
        }
        #expect(times == ["21:00", "13:00"])
    }
}
