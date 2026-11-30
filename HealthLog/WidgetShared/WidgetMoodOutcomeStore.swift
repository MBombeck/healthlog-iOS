import Foundation

/// **Bughunt 5, M12 — what a tap on a mood-widget face did.**
///
/// Only the app writes the widget snapshot. A tap on a face logged the mood
/// on the server, the widget reloaded from the same snapshot and kept asking
/// "How are you?", and a second tap made a second entry. Sign-out and write
/// errors were just as invisible. Same pattern as ``WidgetDoseOutcomeStore``:
/// ``LogMoodIntent`` leaves the last outcome in the App Group, and the
/// ``MoodProvider`` lays it over the snapshot until the app has written a
/// newer one (which then carries the server's answer).
public struct WidgetMoodOutcomeStore: Sendable {
    public struct Outcome: Codable, Sendable, Equatable {
        /// 1 … 5, as logged.
        public let score: Int
        public let kind: WidgetDoseOutcomeStore.Kind
        public let at: Date

        public init(score: Int, kind: WidgetDoseOutcomeStore.Kind, at: Date) {
            self.score = max(1, min(5, score))
            self.kind = kind
            self.at = at
        }
    }

    /// What the widget shows: the mood to treat as logged and whether the
    /// last tap saved nothing.
    public struct Applied: Equatable, Sendable {
        public let recentMood: WidgetSnapshot.RecentMood?
        public let notSaved: Bool
    }

    static let filename = "widget-mood-outcome.json"

    private let url: URL?

    public init(url: URL? = Self.defaultURL()) {
        self.url = url
    }

    public static func defaultURL(fileManager: FileManager = .default) -> URL? {
        fileManager
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetAppGroup.identifier)?
            .appendingPathComponent(filename, isDirectory: false)
    }

    public func record(score: Int, kind: WidgetDoseOutcomeStore.Kind, now: Date = .now) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Outcome(score: score, kind: kind, at: now)) else { return }
        // Same protection as the dose marker: readable by the widget after
        // first unlock, encrypted before it.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? SensitiveDataBackupExclusion.secureCreatedItem(at: url)
    }

    public func read() -> Outcome? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Outcome.self, from: data)
    }

    public func applied(
        to recentMood: WidgetSnapshot.RecentMood?,
        snapshotGeneratedAt: Date,
        now: Date = .now
    ) -> Applied {
        Self.apply(read(), to: recentMood, snapshotGeneratedAt: snapshotGeneratedAt, now: now)
    }

    /// Pure rule. An outcome counts only while the snapshot predates it (a
    /// newer snapshot is the app's answer and wins) and within the dose
    /// marker's windows. A saved or queued tap is the mood logged at the tap;
    /// one that saved nothing leaves the snapshot's mood and raises the note.
    public static func apply(
        _ outcome: Outcome?,
        to recentMood: WidgetSnapshot.RecentMood?,
        snapshotGeneratedAt: Date,
        now: Date
    ) -> Applied {
        let untouched = Applied(recentMood: recentMood, notSaved: false)
        guard let outcome, outcome.at > snapshotGeneratedAt else { return untouched }
        let age = now.timeIntervalSince(outcome.at)
        guard age >= 0, age <= WidgetDoseOutcomeStore.maxAge else { return untouched }
        if outcome.kind.settlesDose {
            return Applied(recentMood: WidgetSnapshot.RecentMood(score: outcome.score, loggedAt: outcome.at), notSaved: false)
        }
        return Applied(recentMood: recentMood, notSaved: age <= WidgetDoseOutcomeStore.notSavedWindow)
    }
}
