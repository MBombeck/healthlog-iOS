import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// ``ObservedDefaultsString`` changes when its key changed and at no other
/// write to the user defaults; that is what keeps a view reading it still.
@MainActor
@Suite("ObservedDefaultsString follows one key only")
struct ObservedDefaultsStringTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "ObservedDefaultsStringTests.\(UUID().uuidString)")!
    }

    /// Counts how often `value` announces a change while `write` runs.
    private func changes(of observed: ObservedDefaultsString, during write: () -> Void) async -> Int {
        let fired = Fired()
        withObservationTracking { _ = observed.value } onChange: { fired.mark() }
        write()
        // The notification is delivered on the main queue.
        await Task.yield()
        observed.refresh()
        return fired.count
    }

    private final class Fired: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0
        var count: Int {
            lock.withLock { total }
        }

        func mark() {
            lock.withLock { total += 1 }
        }
    }

    @Test("starts with the stored string")
    func startsWithTheStoredString() {
        let defaults = makeDefaults()
        defaults.set("a\nb", forKey: "hl.test.key")
        #expect(ObservedDefaultsString(key: "hl.test.key", defaults: defaults).value == "a\nb")
        #expect(ObservedDefaultsString(key: "hl.test.other", defaults: defaults).value == nil)
    }

    @Test("a write to its key changes the value")
    func ownKeyChangesTheValue() async {
        let defaults = makeDefaults()
        let observed = ObservedDefaultsString(key: "hl.test.key", defaults: defaults)
        let fired = await changes(of: observed) { defaults.set("1.50.0", forKey: "hl.test.key") }
        #expect(observed.value == "1.50.0")
        #expect(fired == 1)
        defaults.removeObject(forKey: "hl.test.key")
        observed.refresh()
        #expect(observed.value == nil)
    }

    @Test("a write to another key, or the same string again, announces nothing")
    func otherWritesAnnounceNothing() async {
        let defaults = makeDefaults()
        defaults.set("1.50.0", forKey: "hl.test.key")
        let observed = ObservedDefaultsString(key: "hl.test.key", defaults: defaults)
        let other = await changes(of: observed) { defaults.set(3, forKey: "hl.healthkit.historicalBackfill.v.user") }
        #expect(other == 0)
        let same = await changes(of: observed) { defaults.set("1.50.0", forKey: "hl.test.key") }
        #expect(same == 0)
        #expect(observed.value == "1.50.0")
    }

    /// The guard: a view never observes these dotted keys through
    /// `@AppStorage` again, which ran it on every write to the user defaults.
    /// Each key has its ``ObservedDefaultsString`` (`.observed`).
    @Test("no view observes the server keys through @AppStorage", arguments: [
        "@AppStorage(ServerFeatureKeys.defaultsKey)",
        "@AppStorage(KnownServerVersion.defaultsKey)",
        "@AppStorage(TreatmentSeriesCapability.defaultsKey)",
    ])
    func noAppStorageOnServerKeys(pattern: String) throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HealthLog")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var scanned = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") where line.contains(pattern) {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                offenders.append(url.lastPathComponent)
            }
        }
        #expect(scanned > 500, "the scan must see the app sources, saw \(scanned) files")
        #expect(offenders.isEmpty, "\(pattern) in \(offenders); use the key's `.observed.value`")
    }
}

// swiftlint:enable force_unwrapping
