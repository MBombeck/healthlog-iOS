import CryptoKit
import Foundation
import Synchronization

/// What this device sent and the server holds because of it, per account: what
/// `replaces` is filled from, for the nutrient totals, the `stats:` totals and
/// the meals of loose samples, and the pulse windows and cycle days this device
/// may take back.
///
/// **It must not leave the device.** On a second phone the full total of the
/// first would read as the second one's own, and its half-filled day would
/// lower it. Two locks, each enough on its own:
///
/// * the files lie in a directory excluded from every backup;
/// * each file names the device that wrote it by a random marker that lives in
///   the keychain as a this-device-only item. A copy that travelled anyway
///   (a direct transfer from phone to phone) meets another marker and is
///   deleted unread.
///
/// While the keychain or the file cannot be read (before the first unlock) the
/// ledger knows nothing and writes nothing. Not knowing is always safe: the
/// server then keeps the higher total and the fuller meal.
public final class DayTotalLedger: Sendable {
    /// Which route it went to. One file each, so a reset of one does not touch
    /// the others.
    enum Family: String, CaseIterable, Sendable {
        case measurements
        case nutrients
        case meals
        case pulse
        case hours
        case cycle

        /// Older days fall out: no sweep looks for deletions that far back, and
        /// a loose meal is not found again past its index. An hour is only
        /// corrected while its day is open; a cycle day whenever its sample is
        /// deleted.
        var keepDays: Int {
            switch self {
            case .measurements, .nutrients, .pulse: 45
            case .meals: 90
            case .hours: 3
            case .cycle: 3650
            }
        }
    }

    /// The totals sent for one day, in the unit they went out in.
    struct Sum: Codable, Sendable, Equatable {
        /// The one the server answered for, `nil` while none was.
        var amount: Double?
        /// Sent without an answer so far, oldest first. Each may be stored.
        var open: [Double] = []
        let unit: String

        /// At most as many as the wire takes: the answered one always, of the
        /// others the newest.
        var known: [Double] {
            let answered = amount.map { [$0] } ?? []
            return answered + open.suffix(DayTotalReplaces.limit - answered.count)
        }
    }

    /// One meal of loose samples.
    struct Meal: Codable, Sendable, Equatable {
        /// The server's word for what it holds, as this device last got it.
        var state: String?
        /// The body that went out and got no answer. Its state is not known
        /// before that very body was answered.
        var open: Data?
        /// The server answered this device for the meal, a refusal included.
        var isAnswered = false
    }

    /// One total as it is sent: `series` is the HealthKit identifier or the
    /// nutrient code, `day` the `yyyy-MM-dd` key.
    struct Total: Sendable, Equatable {
        let series: String
        let day: String
        let amount: Double
        let unit: String
    }

    private static let formatVersion = 4

    private struct File: Codable, Equatable {
        var version: Int
        var device: String
        /// By `series|yyyy-MM-dd`.
        var sums: [String: Sum] = [:]
        /// See ``needsConfirming(_:ownerID:)``.
        var confirmed: Bool?
        /// By `externalId|yyyy-MM-dd`.
        var meals: [String: Meal] = [:]
        /// By `pulse|yyyy-MM-dd` (UTC): one bit per ten-minute window sent.
        var windows: [String: [UInt64]] = [:]
        /// The type of each cycle sample sent, by `sample id|yyyy-MM-dd`.
        var samples: [String: String] = [:]

        mutating func prune(before oldest: String) {
            let isRecent = { (key: String) in (key.split(separator: "|").last.map(String.init) ?? "") >= oldest }
            sums = sums.filter { isRecent($0.key) }
            meals = meals.filter { isRecent($0.key) }
            windows = windows.filter { isRecent($0.key) }
            samples = samples.filter { isRecent($0.key) }
        }
    }

    private let directory: URL?
    private let deviceMark: @Sendable () -> String?
    private let files = Mutex<[String: File]>([:])

    init(directory: URL?, deviceMark: @escaping @Sendable () -> String?) {
        self.directory = directory
        self.deviceMark = deviceMark
    }

    /// `Application Support/HealthLog/DayTotals`.
    static var standardDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("HealthLog", isDirectory: true)
            .appendingPathComponent("DayTotals", isDirectory: true)
    }

    static func key(series: String, day: String) -> String {
        series + "|" + day
    }

    // MARK: - Reads

    /// Every remembered total of `ownerID`, by ``key(series:day:)``.
    func sums(_ family: Family, ownerID: String?) -> [String: Sum] {
        guard let name = Self.name(family, ownerID: ownerID) else { return [:] }
        return files.withLock { load(name, into: &$0)?.sums ?? [:] }
    }

    /// Every remembered meal of `ownerID`, by ``key(series:day:)``.
    func meals(ownerID: String?) -> [String: Meal] {
        guard let name = Self.name(.meals, ownerID: ownerID) else { return [:] }
        return files.withLock { load(name, into: &$0)?.meals ?? [:] }
    }

    /// What to send as `replaces`. A total remembered in another unit is not
    /// comparable and counts as never sent.
    func replaces(_ family: Family, series: String, day: String, unit: String, ownerID: String?) -> DayTotalReplaces {
        guard let sum = sums(family, ownerID: ownerID)[Self.key(series: series, day: day)], sum.unit == unit else {
            return .unknown
        }
        return DayTotalReplaces(sum.known)
    }

    /// **Days from before the ledger.** An update finds it empty, and the days
    /// that did not change since are not sent again: a wrong total of two weeks
    /// ago, deleted after the update, was refused for good. So once per account
    /// the totals this phone offered last and still computes go out again,
    /// claiming nothing.
    /// The server takes one only when it is what it holds, or more, and only
    /// then it is remembered here. A phone that is half filled is refused and
    /// remembers nothing.
    ///
    /// `false` also while the file cannot be read: it is asked again later.
    func needsConfirming(_ family: Family, ownerID: String?) -> Bool {
        guard let name = Self.name(family, ownerID: ownerID) else { return false }
        return files.withLock { load(name, into: &$0).map { $0.confirmed != true } ?? false }
    }

    // MARK: - Writes

    func noteConfirmed(_ family: Family, ownerID: String?, now: Date = Date()) {
        update(family, ownerID: ownerID, now: now) { $0.confirmed = true }
    }

    /// Before the request: from here on each of `totals` may be stored, whether
    /// or not an answer ever comes, and a crash must not lose that.
    func open(_ totals: [Total], family: Family, ownerID: String?, now: Date = Date()) {
        update(totals, family: family, ownerID: ownerID, now: now) { sum, amount in
            guard sum.amount != amount else { return }
            sum.open = (sum.open.filter { $0 != amount } + [amount]).suffix(DayTotalReplaces.limit)
        }
    }

    /// After the answer: the totals the server stored, as they were sent. What
    /// was open before stands there no longer.
    func remember(_ stored: [Total], family: Family, ownerID: String?, now: Date = Date()) {
        update(stored, family: family, ownerID: ownerID, now: now) { sum, amount in
            sum.amount = amount
            sum.open = []
        }
    }

    /// After the answer: the server holds another total than these. What was
    /// remembered beside them stays.
    func withdraw(_ refused: [Total], family: Family, ownerID: String?, now: Date = Date()) {
        update(refused, family: family, ownerID: ownerID, now: now) { sum, amount in
            sum.open.removeAll { $0 == amount }
        }
    }

    private func update(
        _ totals: [Total],
        family: Family,
        ownerID: String?,
        now: Date,
        change: (inout Sum, Double) -> Void
    ) {
        guard !totals.isEmpty else { return }
        update(family, ownerID: ownerID, now: now) { file in
            for total in totals {
                let key = Self.key(series: total.series, day: total.day)
                var sum = file.sums[key].flatMap { $0.unit == total.unit ? $0 : nil } ?? Sum(unit: total.unit)
                change(&sum, total.amount)
                file.sums[key] = sum.known.isEmpty ? nil : sum
            }
        }
    }

    /// Changes the remembered meals of `ownerID`, keyed by ``key(series:day:)``.
    func updateMeals(ownerID: String?, now: Date, change: (inout [String: Meal]) -> Void) {
        update(.meals, ownerID: ownerID, now: now) { file in
            change(&file.meals)
            file.meals = file.meals.filter { $0.value.isAnswered || $0.value.open != nil }
        }
    }

    /// The pulse windows this device sent, by ``key(series:day:)``.
    func windows(ownerID: String?) -> [String: [UInt64]] {
        guard let name = Self.name(.pulse, ownerID: ownerID) else { return [:] }
        return files.withLock { load(name, into: &$0)?.windows ?? [:] }
    }

    func updateWindows(ownerID: String?, now: Date, change: (inout [String: [UInt64]]) -> Void) {
        update(.pulse, ownerID: ownerID, now: now) { file in
            change(&file.windows)
            file.windows = file.windows.filter { $0.value.contains { $0 != 0 } }
        }
    }

    /// The ids of the cycle samples this device sent.
    func cycleSamples(ownerID: String?) -> Set<String> {
        guard let name = Self.name(.cycle, ownerID: ownerID) else { return [] }
        let stored = files.withLock { load(name, into: &$0)?.samples ?? [:] }
        return Set(stored.keys.compactMap { $0.split(separator: "|").first.map(String.init) })
    }

    /// Before the request. `samples`: the id and the day each belongs to.
    func noteCycle(_ samples: [(sample: String, day: String)], type: String, ownerID: String?, now: Date = Date()) {
        guard !samples.isEmpty else { return }
        update(.cycle, ownerID: ownerID, now: now) { file in
            for entry in samples {
                file.samples[Self.key(series: entry.sample, day: entry.day)] = type
            }
        }
    }

    private func update(_ family: Family, ownerID: String?, now: Date, change: (inout File) -> Void) {
        guard let name = Self.name(family, ownerID: ownerID) else { return }
        files.withLock { cache in
            guard let before = load(name, into: &cache) else { return }
            var file = before
            change(&file)
            file.prune(before: Self.oldestDay(family, now: now))
            guard file != before else { return }
            cache[name] = file
            save(file, name: name)
        }
    }

    /// Sign-out, account change, or a data reset (then per family).
    func forget(ownerID: String?, families: [Family] = Family.allCases) {
        files.withLock { cache in
            for name in families.compactMap({ Self.name($0, ownerID: ownerID) }) {
                cache[name] = nil
                url(name).map { try? FileManager.default.removeItem(at: $0) }
            }
        }
    }

    /// The server changed or the account is gone: every account's totals.
    func forgetAll() {
        files.withLock { cache in
            cache = [:]
            directory.map { try? FileManager.default.removeItem(at: $0) }
        }
    }

    // MARK: - File

    private func load(_ name: String, into cache: inout [String: File]) -> File? {
        if let file = cache[name] { return file }
        guard let url = url(name), let device = deviceMark() else { return nil }
        var file = File(version: Self.formatVersion, device: device)
        if FileManager.default.fileExists(atPath: url.path) {
            // Present but sealed: unknown, never treated as empty.
            guard let data = try? Data(contentsOf: url) else { return nil }
            if let stored = try? JSONDecoder().decode(File.self, from: data),
               stored.version == Self.formatVersion, stored.device == device
            {
                file = stored
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        cache[name] = file
        return file
    }

    private func save(_ file: File, name: String) {
        guard let directory, let url = url(name) else { return }
        do {
            try SensitiveDataBackupExclusion.prepareDirectory(at: directory)
            try JSONEncoder().encode(file).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try SensitiveDataBackupExclusion.secureCreatedItem(at: url)
        } catch {
            // Lost with the process: the next one says "never sent".
            HLLog.storage.error("what was sent could not be kept")
        }
    }

    private func url(_ name: String) -> URL? {
        directory?.appendingPathComponent(name + ".json", isDirectory: false)
    }

    private static func name(_ family: Family, ownerID: String?) -> String? {
        guard let owner = ownerID?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty else { return nil }
        let token = SHA256.hash(data: Data(owner.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return token + "." + family.rawValue
    }

    private static func oldestDay(_ family: Family, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = calendar.date(byAdding: .day, value: -family.keepDays, to: now) ?? now
        return CalendarDate.key(forPicked: day, calendar: calendar)
    }
}
