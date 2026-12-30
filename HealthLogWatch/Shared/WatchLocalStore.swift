import Foundation

// MARK: - What the watch remembers itself (#366)

/// One small file in the watch's App Group container, with the protection and
/// the no-backup rule of ``WatchSnapshotStore``. Health data, so every file is
/// removed when its account leaves.
struct WatchLocalStore<Value: Codable> {
    private let url: URL?

    init(url: URL?) {
        self.url = url
    }

    init(filename: String) {
        self.init(url: WatchAppGroup.containerURL()?.appendingPathComponent(filename, isDirectory: false))
    }

    func read() -> Value? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func write(_ value: Value) {
        guard let url, let data = try? JSONEncoder().encode(value) else { return }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try SensitiveDataBackupExclusion.secureCreatedItem(at: url)
        } catch {
            return
        }
    }

    func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

extension WatchLocalStore where Value == WatchDoseTracker {
    /// The doses tapped on the wrist. The app writes it, the watch face reads
    /// it beside the snapshot.
    static var doses: WatchLocalStore {
        WatchLocalStore(filename: "watch-doses.json")
    }
}
