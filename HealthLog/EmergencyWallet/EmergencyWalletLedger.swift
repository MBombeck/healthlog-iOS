import Foundation

/// What the app remembers about the Wallet pass between launches (#193):
/// the `contentChangedAt` of its last add or replace, whether it already
/// asked to remove a withdrawn pass, and until when the signer asked it to
/// wait. Keyed by serial number. Never the pass bytes: PassKit keeps those.
public struct EmergencyWalletLedger {
    static let defaultsKey = "hl.emergencyWallet.ledger.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private struct Entry: Codable, Equatable {
        var contentChangedAt: Date?
        var askedRemoval = false
        /// The version Wallet refused to take, and when: that version is
        /// left alone for a while instead of being downloaded on every refresh.
        var refusedChangedAt: Date?
        var refusedAt: Date?
    }

    private struct Book: Codable, Equatable {
        var entries: [String: Entry] = [:]
        var retryNotBefore: Date?
    }

    private func read() -> Book {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let book = try? JSONDecoder().decode(Book.self, from: data) else { return Book() }
        return book
    }

    private func write(_ book: Book) {
        guard let data = try? JSONEncoder().encode(book) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    public func contentChangedAt(serial: String) -> Date? {
        read().entries[serial]?.contentChangedAt
    }

    /// The version the app last added or replaced. The other entries stay:
    /// the caller's own pass and a managed profile's pass each keep their
    /// own bookkeeping across a change of the record on screen.
    public func recordInstalled(serial: String, contentChangedAt: Date?) {
        var book = read()
        let asked = book.entries[serial]?.askedRemoval ?? false
        book.entries[serial] = Entry(contentChangedAt: contentChangedAt, askedRemoval: asked)
        write(book)
    }

    /// Wallet refused to replace the pass with this version.
    public func recordReplaceRefused(serial: String, contentChangedAt: Date?, at date: Date) {
        var book = read()
        var entry = book.entries[serial] ?? Entry()
        entry.refusedChangedAt = contentChangedAt
        entry.refusedAt = date
        book.entries[serial] = entry
        write(book)
    }

    /// Whether Wallet refused exactly this version within `interval`. A
    /// newer version on the server is a new question.
    public func replaceRefused(serial: String, contentChangedAt: Date?, now: Date, within interval: TimeInterval) -> Bool {
        guard let entry = read().entries[serial], let refusedAt = entry.refusedAt,
              entry.refusedChangedAt == contentChangedAt else { return false }
        let age = now.timeIntervalSince(refusedAt)
        return age >= 0 && age < interval
    }

    public func askedRemoval(serial: String) -> Bool {
        read().entries[serial]?.askedRemoval ?? false
    }

    public func recordAskedRemoval(serial: String) {
        var book = read()
        var entry = book.entries[serial] ?? Entry()
        entry.askedRemoval = true
        book.entries[serial] = entry
        write(book)
    }

    public func forget(serial: String) {
        var book = read()
        book.entries[serial] = nil
        write(book)
    }

    public var retryNotBefore: Date? {
        read().retryNotBefore
    }

    public func setRetryNotBefore(_ date: Date?) {
        var book = read()
        book.retryNotBefore = date
        write(book)
    }

    /// Sign-out: the bookkeeping belongs to the leaving account's pass. Its
    /// serial, `contentChangedAt`, the removal answer and the signer's
    /// `Retry-After` all go, so the next account starts with an empty book.
    public func clearOnLogout() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
