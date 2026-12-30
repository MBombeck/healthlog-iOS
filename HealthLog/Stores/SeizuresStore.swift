import Foundation
import Observation

/// The quick log's timer: when the seizure began, the type picked for it,
/// the rescue doses stamped while it ran and, once stop was pressed, when it
/// ended. Kept on disk by ``SeizureTimerStore`` with every change, so it
/// survives leaving the page, an app switch and the app being ended. The
/// idempotency key stays with it until the server has the seizure, and from
/// the first stop on the body is frozen: every retry sends the same duration
/// under the same key, so the seizure lands exactly once and as timed.
public struct SeizureTimerState: Sendable, Equatable, Codable {
    public let startedAt: Date
    public var typeProfileId: String?
    public var rescue: [SeizureRescueDoseCreate]
    public let idempotencyKey: IdempotencyKey
    /// Set by the first stop and never moved again.
    public var stoppedAt: Date?

    public init(
        startedAt: Date,
        typeProfileId: String?,
        rescue: [SeizureRescueDoseCreate] = [],
        idempotencyKey: IdempotencyKey = IdempotencyKey(),
        stoppedAt: Date? = nil
    ) {
        self.startedAt = startedAt
        self.typeProfileId = typeProfileId
        self.rescue = rescue
        self.idempotencyKey = idempotencyKey
        self.stoppedAt = stoppedAt
    }

    /// `false` once stop was pressed, also while the save still waits.
    public var isRunning: Bool {
        stoppedAt == nil
    }

    /// Whole seconds from the start to `now`, or to the stop once there was
    /// one; never below zero.
    public func elapsed(at now: Date) -> Int {
        let end = stoppedAt.map { min($0, now) } ?? now
        return max(0, Int(end.timeIntervalSince(startedAt).rounded(.down)))
    }

    /// The seizure the stop sends: the exact start, the timed duration (at
    /// least one second), witnessed because somebody ran the timer, and the
    /// doses given while it ran. A stopped timer ignores `now` and sends its
    /// own end.
    public func write(stoppedAt now: Date) -> SeizureEventWrite {
        let end = stoppedAt ?? now
        return SeizureEventWrite(
            mode: .create,
            typeProfileId: typeProfileId,
            onsetAt: SeizureDateFormat.wire(startedAt),
            onsetPrecision: .exact,
            durationSec: max(1, Int(end.timeIntervalSince(startedAt).rounded())),
            durationSource: .timed,
            witnessed: true,
            rescueDoses: rescue
        )
    }

    private enum CodingKeys: String, CodingKey {
        case startedAt, typeProfileId, rescue, idempotencyKey, stoppedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        typeProfileId = try c.decodeIfPresent(String.self, forKey: .typeProfileId)
        rescue = try c.decodeIfPresent([SeizureRescueDoseCreate].self, forKey: .rescue) ?? []
        idempotencyKey = try IdempotencyKey(raw: c.decode(String.self, forKey: .idempotencyKey))
        stoppedAt = try c.decodeIfPresent(Date.self, forKey: .stoppedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encodeIfPresent(typeProfileId, forKey: .typeProfileId)
        try c.encode(rescue, forKey: .rescue)
        try c.encode(idempotencyKey.raw, forKey: .idempotencyKey)
        try c.encodeIfPresent(stoppedAt, forKey: .stoppedAt)
    }
}

/// Where the running timer lives between launches: one small file in
/// Application Support, written with every change under the protection the
/// app's other local health records use
/// (`completeUntilFirstUserAuthentication`), kept out of the backup and
/// removed when the timer ends, is discarded or the account signs out.
struct SeizureTimerStore: Sendable {
    let url: URL?

    static var standard: SeizureTimerStore {
        SeizureTimerStore(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("HealthLog", isDirectory: true)
            .appendingPathComponent("seizure-timer.json", isDirectory: false))
    }

    /// The stored timer; a missing or unreadable file reads as none.
    func load() -> SeizureTimerState? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SeizureTimerState.self, from: data)
    }

    func save(_ state: SeizureTimerState?) {
        guard let url else { return }
        guard let state else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = url
            try? target.setResourceValues(values)
        } catch {
            HLLog.ui.error("Seizure timer could not be kept on disk")
        }
    }
}

/// `@MainActor @Observable` store of the seizure diary (server v1.48.0,
/// #182 A4). Loads the whole diary in one read, runs the quick-log timer
/// and sends every write through ``SeizuresRepository``. The counts, the
/// cluster episodes and the thresholds are the server's; nothing here
/// recounts them.
@MainActor
@Observable
public final class SeizuresStore {
    public private(set) var diary: SeizureDiaryDTO?
    public private(set) var isLoading = false
    /// A `403 seizures.disabled`: the module is off for this record.
    public private(set) var isDisabled = false
    public private(set) var lastError: String?
    /// The quick-log timer, `nil` while none runs. A stopped timer whose
    /// save still waits stays here, frozen at its stop.
    public private(set) var timer: SeizureTimerState?
    /// The seizure the last stop recorded, for "Add details".
    public private(set) var lastRecorded: SeizureEventDTO?
    /// The type the quick log offers next: the one of the newest seizure.
    public private(set) var pickedTypeId: String?
    /// Seizures before the diary's window that "Load more" brought in,
    /// newest first. The summary stays the server's 90 days.
    public private(set) var olderEvents: [SeizureEventDTO] = []
    /// How far back the list reaches, in days: the diary's own 90 at first,
    /// then 90 more with every "Load more", up to three years.
    public private(set) var reachDays = SeizuresStore.windowDays
    public private(set) var isLoadingOlder = false
    /// An older read held more seizures than the server returns at once.
    public private(set) var olderTruncated = false
    /// Seizure ids a link asked for that the server does not know.
    public private(set) var notFoundIDs: Set<String> = []
    /// Seizure ids being looked up outside what is loaded.
    public private(set) var lookingUpIDs: Set<String> = []
    /// Seizures a link opened that lie outside everything else loaded.
    private var linked: [String: SeizureEventDTO] = [:]

    private let repository: SeizuresRepository
    private let timerStore: SeizureTimerStore
    private let eventReadOpen: @MainActor () -> Bool
    private let now: @MainActor () -> Date
    private var generation = 0
    /// Fired when a seizure is timed or entered, whatever becomes of the save.
    @ObservationIgnored var onSeizureLogged: (@MainActor () -> Void)?

    /// The diary's own window, in days.
    public nonisolated static let windowDays = 90

    /// Picks up a timer the app was ended with.
    init(
        repository: SeizuresRepository,
        timerStore: SeizureTimerStore,
        eventReadOpen: @escaping @MainActor () -> Bool = { ServerFeatureKeys.isOpen(.seizuresEventRead) },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.repository = repository
        self.timerStore = timerStore
        self.eventReadOpen = eventReadOpen
        self.now = now
        timer = timerStore.load()
    }

    public convenience init(repository: SeizuresRepository) {
        self.init(repository: repository, timerStore: .standard)
    }

    // MARK: - Read

    public func load() async {
        let started = generation
        isLoading = true
        defer { if started == generation { isLoading = false } }
        do {
            let fresh = try await repository.diary()
            guard started == generation else { return }
            apply(fresh)
            isDisabled = false
            lastError = nil
            try await refreshBeyondWindow(started: started)
        } catch {
            guard started == generation else { return }
            applyError(error)
        }
    }

    public var types: [SeizureTypeDTO] {
        diary?.activeTypes ?? []
    }

    /// The list "Recorded seizures": the diary's window and every older
    /// seizure loaded since, newest first, each once.
    public var events: [SeizureEventDTO] {
        let recent = diary?.events ?? []
        let known = Set(recent.map(\.id))
        return recent + olderEvents.filter { !known.contains($0.id) }
    }

    /// `true` while the list does not yet reach three years back.
    public var canLoadOlder: Bool {
        diary != nil && reachDays < SeizuresRepository.maxDiarySpanDays
    }

    /// Reaches 90 days further back, at most three years in all.
    public func loadOlder() async {
        guard canLoadOlder, !isLoadingOlder else { return }
        let started = generation
        let next = min(reachDays + Self.windowDays, SeizuresRepository.maxDiarySpanDays)
        let today = now()
        // One day of overlap with what is loaded, so no seizure falls between.
        let to = Self.daysBack(reachDays - 1, from: today)
        let from = Self.daysBack(next, from: today)
        isLoadingOlder = true
        defer { if started == generation { isLoadingOlder = false } }
        do {
            let page = try await repository.diary(from: from, to: to)
            guard started == generation else { return }
            olderEvents = Self.merged(olderEvents, page.events)
            olderTruncated = olderTruncated || page.truncated
            reachDays = next
            lastError = nil
        } catch {
            guard started == generation else { return }
            applyError(error)
        }
    }

    // MARK: - Quick log

    public func startTimer(at now: Date = .now) {
        guard timer == nil else { return }
        onSeizureLogged?()
        lastRecorded = nil
        keep(SeizureTimerState(startedAt: now, typeProfileId: pickedTypeId))
    }

    /// Picks the type; a running timer takes it over, a stopped one keeps
    /// the body its stop froze.
    public func pick(typeId: String?) {
        pickedTypeId = typeId
        guard var running = timer, running.isRunning else { return }
        running.typeProfileId = typeId
        keep(running)
    }

    /// Stamps a dose of the type's rescue drug at `now`, as the plan names it.
    public func stampRescue(at now: Date = .now) {
        guard var running = timer, running.isRunning, running.rescue.count < SeizureEventWrite.maxRescueDoses,
              let type = diary?.type(id: running.typeProfileId), type.hasRescueMedication else { return }
        running.rescue.append(.fromPlan(type, givenAt: now))
        keep(running)
    }

    /// Nothing is recorded and the start time is lost.
    public func discardTimer() {
        keep(nil)
    }

    /// Sends the timed seizure. The first stop freezes the end; on a failure
    /// the timer stays, stopped, with its start, its end and its key, so a
    /// retry sends the very same seizure and it lands once.
    @discardableResult
    public func stopTimer(at now: Date = .now) async -> SeizureEventDTO? {
        guard var running = timer else { return nil }
        if running.isRunning {
            running.stoppedAt = now
            keep(running)
            onSeizureLogged?()
        }
        let started = generation
        do {
            let event = try await repository.createEvent(running.write(stoppedAt: now), idempotencyKey: running.idempotencyKey)
            guard started == generation else { return nil }
            keep(nil)
            lastRecorded = event
            lastError = nil
            await load()
            return event
        } catch {
            guard started == generation else { return nil }
            applyError(error)
            return nil
        }
    }

    public func dismissRecorded() {
        lastRecorded = nil
    }

    // MARK: - Events

    @discardableResult
    func create(_ write: SeizureEventWrite, attempt: CreateAttempt<SeizureEventWrite>) async -> SeizureEventDTO? {
        onSeizureLogged?()
        return await mutate {
            try await attempt.send(write) { try await self.repository.createEvent($0, idempotencyKey: $1) }
        }
    }

    @discardableResult
    public func update(id: String, _ write: SeizureEventWrite) async -> SeizureEventDTO? {
        await mutate { try await self.repository.updateEvent(id: id, write) }
    }

    @discardableResult
    public func delete(_ event: SeizureEventDTO) async -> Bool {
        await mutate { try await self.repository.deleteEvent(id: event.id) } != nil
    }

    public func event(id: String) -> SeizureEventDTO? {
        diary?.events.first { $0.id == id } ?? olderEvents.first { $0.id == id } ?? linked[id]
    }

    /// Finds a seizure a link opened when it is not loaded: the diary first
    /// (a cold start), then the server beyond the window (``lookUp(_:near:)``).
    /// Only when that finds nothing is the id in ``notFoundIDs``.
    /// `day`: the seizure's day, when the link knows it (calendar, day view).
    public func resolve(eventID id: String, near day: Date? = nil) async {
        if diary == nil { await load() }
        guard diary != nil, event(id: id) == nil, !lookingUpIDs.contains(id) else { return }
        let started = generation
        lookingUpIDs.insert(id)
        defer { if started == generation { lookingUpIDs.remove(id) } }
        do {
            let found = try await lookUp(id, near: day)
            guard started == generation else { return }
            if let found {
                linked[id] = found
                notFoundIDs.remove(id)
            } else {
                notFoundIDs.insert(id)
            }
            lastError = nil
        } catch {
            guard started == generation else { return }
            applyError(error)
        }
    }

    // MARK: - Rescue doses

    @discardableResult
    func addRescueDose(
        eventId: String,
        _ body: SeizureRescueDoseCreate,
        attempt: CreateAttempt<SeizureRescueDoseCreate>
    ) async -> SeizureRescueDoseDTO? {
        await mutate {
            try await attempt.send(body) {
                try await self.repository.addRescueDose(eventId: eventId, $0, idempotencyKey: $1)
            }
        }
    }

    @discardableResult
    public func setRescueEffect(_ effect: SeizureRescueEffect, dose: SeizureRescueDoseDTO) async -> Bool {
        await mutate {
            try await self.repository.updateRescueDose(
                eventId: dose.eventId, doseId: dose.id, SeizureRescueDosePatch(effect: effect)
            )
        } != nil
    }

    @discardableResult
    public func deleteRescueDose(_ dose: SeizureRescueDoseDTO) async -> Bool {
        await mutate { () async throws -> Bool in
            do {
                try await self.repository.deleteRescueDose(eventId: dose.eventId, doseId: dose.id)
            } catch HLError.server(status: 404, code: _, message: _) {
                // Gone already: an earlier delete whose answer was lost.
            }
            return true
        } != nil
    }

    // MARK: - Types and rule

    @discardableResult
    public func createType(_ write: SeizureTypeWrite) async -> SeizureTypeDTO? {
        await mutate { try await self.repository.createType(write) }
    }

    @discardableResult
    public func updateType(id: String, _ write: SeizureTypeWrite) async -> SeizureTypeDTO? {
        await mutate { try await self.repository.updateType(id: id, write) }
    }

    /// `false` with ``lastError`` set when the type still names seizures.
    @discardableResult
    public func deleteType(_ type: SeizureTypeDTO) async -> Bool {
        await mutate { try await self.repository.deleteType(id: type.id) } != nil
    }

    @discardableResult
    public func updateRule(_ rule: SeizureClusterRule) async -> Bool {
        await mutate { try await self.repository.updateSettings(rule) } != nil
    }

    // MARK: - Logout

    public func clearOnLogout() {
        generation += 1
        diary = nil
        isLoading = false
        isDisabled = false
        lastError = nil
        keep(nil)
        lastRecorded = nil
        pickedTypeId = nil
        olderEvents = []
        reachDays = Self.windowDays
        isLoadingOlder = false
        olderTruncated = false
        notFoundIDs = []
        lookingUpIDs = []
        linked = [:]
    }

    /// Test seam: a diary without a request.
    func seedForTesting(_ diary: SeizureDiaryDTO) {
        apply(diary)
    }

    // MARK: - Private

    /// One seizure outside the loaded window, or `nil` when the server has
    /// none by that id. With `seizures.event-read` (server 1.50) the single
    /// read; without it the diary around `day` when the link knows the day,
    /// then once the last three years.
    private func lookUp(_ id: String, near day: Date?) async throws -> SeizureEventDTO? {
        if eventReadOpen() {
            return try await repository.event(id: id)
        }
        if let day {
            let around = try await repository.diary(from: Self.daysBack(2, from: day), to: Self.daysBack(-2, from: day))
            if let hit = around.events.first(where: { $0.id == id }) { return hit }
        }
        let today = now()
        let span = try await repository.diary(
            from: Self.daysBack(SeizuresRepository.maxDiarySpanDays, from: today), to: today
        )
        return span.events.first { $0.id == id }
    }

    /// After a fresh diary: the older seizures and the linked ones again, so
    /// an edit or a delete shows there too.
    private func refreshBeyondWindow(started: Int) async throws {
        if reachDays > Self.windowDays {
            let today = now()
            let page = try await repository.diary(
                from: Self.daysBack(reachDays, from: today), to: Self.daysBack(Self.windowDays - 1, from: today)
            )
            guard started == generation else { return }
            olderEvents = Self.merged([], page.events)
            olderTruncated = page.truncated
        }
        for (id, stored) in linked where diary?.events.contains(where: { $0.id == id }) != true
            && !olderEvents.contains(where: { $0.id == id })
        {
            let fresh = try await lookUp(id, near: SeizureDateFormat.parse(stored.onsetAt))
            guard started == generation else { return }
            linked[id] = fresh
            if fresh == nil { notFoundIDs.insert(id) }
        }
    }

    private static func daysBack(_ days: Int, from date: Date) -> Date {
        date.addingTimeInterval(-Double(days) * 86400)
    }

    /// Each seizure once, newest first.
    private static func merged(_ held: [SeizureEventDTO], _ fresh: [SeizureEventDTO]) -> [SeizureEventDTO] {
        var byID: [String: SeizureEventDTO] = [:]
        for event in held + fresh {
            byID[event.id] = event
        }
        return byID.values.sorted { ($0.onsetAt, $0.id) > ($1.onsetAt, $1.id) }
    }

    /// Every change of the timer goes to disk with it.
    private func keep(_ state: SeizureTimerState?) {
        timer = state
        timerStore.save(state)
    }

    /// One write, then the whole diary again (the summary and the clusters
    /// are the server's and change with every write). `nil` on a failure,
    /// with the sentence in ``lastError``.
    private func mutate<Value: Sendable>(_ write: @escaping @Sendable () async throws -> Value) async -> Value? {
        let started = generation
        do {
            let value = try await write()
            guard started == generation else { return nil }
            lastError = nil
            await load()
            return value
        } catch {
            guard started == generation else { return nil }
            applyError(error)
            return nil
        }
    }

    private func apply(_ fresh: SeizureDiaryDTO) {
        diary = fresh
        let active = fresh.activeTypes
        if let picked = pickedTypeId, active.contains(where: { $0.id == picked }) { return }
        let newest = fresh.events.first { event in active.contains { $0.id == event.typeProfileId } }?.typeProfileId
        pickedTypeId = newest ?? active.first?.id
    }

    private func applyError(_ error: Error) {
        if SeizuresRepository.isSeizuresDisabled(error) {
            isDisabled = true
            diary = nil
            lastError = nil
            return
        }
        HLLog.ui.error("Seizure diary request failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = SeizureErrorWording.sentence(for: error)
    }
}

extension SeizuresStore: LogoutClearable {}

/// The sentence a failed diary request shows.
enum SeizureErrorWording {
    static func sentence(for error: Error) -> String {
        if SeizuresRepository.isTypeInUse(error) { return String(localized: "seizures.types.inUse") }
        if SeizuresRepository.isTypeLimit(error) { return String(localized: "seizures.types.limit") }
        return HLError.userFacingText(for: error)
    }
}
