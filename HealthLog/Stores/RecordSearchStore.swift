import Foundation
import Observation

/// The search over the whole record (#289): what is typed, and the answer
/// to it. One store for both places the search stands in, the page on the
/// phone and the sidebar of a wide window, so a window that changes its shape
/// keeps the words and the hits.
///
/// Asks once typing pauses, and a newer word cancels the request before it. The
/// hits of the word before stand in for a moment, dimmed, so nothing blinks
/// between two letters (``showsEarlierWord``). They go when the answer takes
/// longer than ``patience`` or the server asks to wait. "No matches" never
/// stands in: it would speak of a word nobody has searched for yet.
///
/// **PHI.** The words and the hits live in memory only and are never logged.
/// They go on sign-out and when another record is chosen. Every request has a
/// ``generation``, and an answer whose generation is over is dropped, whether a
/// newer word or a sign-out ended it. The app lock takes the screens away and
/// leaves the store, so an unlock finds the search as it was.
@MainActor
@Observable
final class RecordSearchStore {
    enum Phase: Equatable {
        /// Too little typed to search for.
        case idle
        /// The answer is on its way and nothing stands in for it.
        case searching
        /// The server asked to wait; the search goes on by itself.
        case waiting
        case loaded(RecordSearchAnswer)
        case failed
    }

    /// Bound to the search field.
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            queryDidChange()
        }
    }

    private(set) var phase: Phase = .idle
    /// A request is out while an answer is still on screen.
    private(set) var isRefreshing = false
    /// The words the answer on screen belongs to.
    private(set) var answered: String?
    /// The server has no search, or the share does not cover the whole
    /// record: the ways into the search go away. Held for the session.
    private(set) var isRefused = false
    /// The kinds the person opened beyond the first hits.
    private(set) var expanded: Set<RecordSearchKind> = []

    @ObservationIgnored private let repository: RecordSearchRepository
    /// The shared record the session acts in.
    @ObservationIgnored private let sharedRecord: @MainActor () -> AccountAccessEntry?
    /// The pause in typing before a request goes out.
    @ObservationIgnored private let pause: Duration
    /// Every wait of the store; injected for the tests.
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0
    /// The words the store searches for now.
    private var asked: String?
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private(set) var standInTask: Task<Void, Never>?

    /// How long the hits of the word before stand in for the next ones.
    static let patience: Duration = .seconds(2)

    init(
        repository: RecordSearchRepository,
        sharedRecord: @escaping @MainActor () -> AccountAccessEntry? = { nil },
        pause: Duration = .milliseconds(300),
        wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.sharedRecord = sharedRecord
        self.pause = pause
        self.wait = wait
    }

    /// Whether anything is typed.
    var isActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The hits on screen belong to the word before; the ones for what is
    /// typed now are on their way.
    var showsEarlierWord: Bool {
        guard case .loaded = phase else { return false }
        return answered != asked
    }

    // MARK: - Hits

    /// The hits of a group that are on screen.
    func shownHits(of group: RecordSearchGroup) -> [RecordSearchHit] {
        expanded.contains(group.kind) ? group.hits : Array(group.hits.prefix(RecordSearchRepository.firstLimit))
    }

    /// Whether "Load more" can bring further hits of the group.
    func canShowMore(of group: RecordSearchGroup) -> Bool {
        !expanded.contains(group.kind) && (group.hasMore || group.hits.count > RecordSearchRepository.firstLimit)
    }

    /// Whether the further hits of the group are on their way.
    func isLoadingMore(of group: RecordSearchGroup) -> Bool {
        isRefreshing && expanded.contains(group.kind)
    }

    /// Opens a group up to the most the server gives. Asks again only while
    /// the answer on screen is the short one.
    func showMore(of group: RecordSearchGroup) {
        guard !showsEarlierWord, canShowMore(of: group) else { return }
        let hasFullAnswer = !expanded.isEmpty
        expanded.insert(group.kind)
        if !hasFullAnswer { ask(after: .zero) }
    }

    /// Whether a more exact word would help: the server gave all it gives of
    /// an opened group, or stopped before the oldest entries.
    func isCutShort(_ answer: RecordSearchAnswer) -> Bool {
        answer.isTruncated || answer.groups.contains { $0.hasMore && expanded.contains($0.kind) && !isRefreshing }
    }

    // MARK: - Asking

    /// Asks the same words again after a failure.
    func retry() {
        phase = .searching
        ask(after: .zero)
    }

    private func queryDidChange() {
        guard let words = RecordSearchRepository.wireQuery(query) else {
            cancel()
            asked = nil
            answered = nil
            expanded = []
            phase = .idle
            return
        }
        // A space at the end is no new search.
        guard words != asked else { return }
        asked = words
        expanded = []
        ask(after: pause)
    }

    private func ask(after pause: Duration) {
        cancel()
        guard let words = asked else { return }
        if case let .loaded(answer) = phase, !answer.groups.isEmpty { isRefreshing = true } else { phase = .searching }
        let isMore = !expanded.isEmpty
        let limit = isMore ? RecordSearchRepository.fullLimit : RecordSearchRepository.firstLimit
        let started = generation
        task = Task { [weak self, wait] in
            do {
                try await wait(pause)
                guard let answer = try await self?.answer(to: words, limit: limit, generation: started) else { return }
                self?.finish(.loaded(answer), generation: started)
            } catch {
                self?.fail(error, isMore: isMore, generation: started)
            }
        }
        guard showsEarlierWord else { return }
        standInTask = Task { [weak self, wait] in
            guard await (try? wait(pause + Self.patience)) != nil else { return }
            self?.dropEarlierWord(generation: started)
        }
    }

    /// Takes the hits of the word before away while the answer is not there.
    private func dropEarlierWord(generation started: Int) {
        guard started == generation, showsEarlierWord else { return }
        isRefreshing = false
        phase = .searching
    }

    /// One request; one more when the server asked to wait (twenty searches a
    /// minute) or another device's search took the turn (`409`).
    private func answer(to words: String, limit: Int, generation started: Int) async throws -> RecordSearchAnswer {
        do {
            return try await repository.search(words, limit: limit)
        } catch {
            guard let delay = Self.delayBeforeRetry(error) else { throw error }
            hold(isLong: delay > Self.patience, generation: started)
            try await wait(delay)
            return try await repository.search(words, limit: limit)
        }
    }

    /// The server put the request off: nothing stands in for its answer, and a
    /// wait of some length says so. The further hits of a word already on
    /// screen keep theirs.
    private func hold(isLong: Bool, generation started: Int) {
        guard started == generation else { return }
        dropEarlierWord(generation: started)
        if isLong, phase == .searching { phase = .waiting }
    }

    nonisolated static func delayBeforeRetry(_ error: Error) -> Duration? {
        switch error as? HLError {
        case let .rateLimited(retryAfter): .seconds(min(max(retryAfter ?? 5, 1), 60))
        case let .server(status, _, _) where status == 409: .seconds(1)
        default: nil
        }
    }

    private func finish(_ next: Phase, generation started: Int) {
        guard started == generation else { return }
        standInTask?.cancel()
        isRefreshing = false
        answered = asked
        if case let .loaded(answer) = next, sharedRecord() != nil {
            phase = .loaded(answer.forSharedRecord)
        } else {
            phase = next
        }
    }

    private func fail(_ error: Error, isMore: Bool, generation started: Int) {
        // A newer word, a cleared field or a sign-out ended this one.
        guard started == generation else { return }
        if RecordSearchAvailability.isRefusal(error) {
            isRefused = true
        } else if isMore, case .loaded = phase {
            // The first hits stay, and "Load more" is there to try again.
            expanded = []
            isRefreshing = false
            return
        }
        finish(.failed, generation: started)
    }

    /// Ends the request that is out: its generation is over, whatever it still
    /// brings.
    private func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        standInTask?.cancel()
        standInTask = nil
        isRefreshing = false
    }

    // MARK: - Logout

    func clearOnLogout() {
        cancel()
        query = ""
        asked = nil
        answered = nil
        expanded = []
        phase = .idle
        isRefused = false
    }
}

extension RecordSearchStore: LogoutClearable {}
