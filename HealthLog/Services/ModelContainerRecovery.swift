import Foundation
import SwiftData

/// Shared non-trapping floor for the SwiftData `makeWithRecovery()` ladders
/// (`OutboxQueue`, `SWRCache`, `GLP1LocalRepository`,
/// `CoachChatStore`).
///
/// Audit M2: those recovery paths previously closed with `try!` on the
/// in-memory `ModelContainer` build. In-memory creation effectively never
/// throws, but a `try!` on the *exact path that exists to avoid a hard launch
/// failure* defeats its own purpose — a schema-init OOM (or any future SwiftData
/// quirk) would hard-trap at launch.
///
/// `recoveredInMemoryContainer` replaces that `try!` with a two-stage degrade:
///
///   1. Build the in-memory container for the store's real schema.
///   2. If that throws, log `.fault` and fall back to an **empty-schema**
///      (`Schema([])`) in-memory container — the minimal possible SwiftData
///      store, which carries no migration/model surface to fail on.
///
/// Stage 2 returning a container with none of the store's models means the
/// store's fetches resolve to empty and its inserts/saves throw — but every
/// caller of these stores already swallows operation-level errors (fetch → `[]`,
/// insert/clear → log + continue). So a stage-2 floor degrades to a *disabled*
/// store, never a crash. The app stays alive; the affected offline subsystem is
/// inert until the next clean launch, which is strictly better than trapping.
///
/// The empty-schema build is itself wrapped: in the (astronomically unlikely)
/// event SwiftData cannot even open an empty in-memory store, we surface a
/// descriptive `preconditionFailure` so a crash log is actionable — but this is
/// not reachable in practice and is never hit on the happy path.
enum ModelContainerRecovery {
    /// Builds an in-memory `ModelContainer` for the supplied schema, degrading
    /// to an empty-schema in-memory container (logged at `.fault`) rather than
    /// trapping if the primary build throws. Never returns an optional —
    /// callers keep their non-optional `container` field unchanged.
    ///
    /// - Parameters:
    ///   - log: the subsystem logger to record a `.fault` on degrade.
    ///   - subsystem: short label for the fault line (e.g. `"Outbox"`).
    ///   - build: the store's own `makeInMemory()` factory.
    static func recoveredInMemoryContainer(
        log: HLLogger,
        subsystem: String,
        build: () throws -> ModelContainer
    ) -> ModelContainer {
        do {
            return try build()
        } catch {
            log.fault(
                "\(subsystem) in-memory fallback failed to build its schema — degrading to an empty inert store: \(LogSanitizer.redact(String(describing: error)))"
            )
            do {
                return try ModelContainer(
                    for: Schema([]),
                    configurations: [
                        ModelConfiguration(isStoredInMemoryOnly: true)
                    ]
                )
            } catch {
                // Unreachable in practice: an empty-schema in-memory store has
                // no model/migration surface to fail on. A descriptive
                // precondition makes the crash log actionable if it ever fires.
                preconditionFailure(
                    "\(subsystem): even an empty in-memory ModelContainer could not be built — SwiftData runtime is unusable: \(error)"
                )
            }
        }
    }

    /// Open a persistent store, or degrade for this process without
    /// destroying it when the failure is transient.
    ///
    /// 1.2: the SWR cache, the GLP-1 store and the coach
    /// chat store used to delete their whole directory on ANY open failure and
    /// retry. A background launch before the first unlock cannot open a
    /// `completeUntilFirstUserAuthentication` store, so that ladder could wipe
    /// local-only data that would have opened fine on the next launch (the G-9
    /// bug the Outbox already fixed). Now only a store classified `corrupt`
    /// reaches `discardCorrupt` (each store keeps its previous corrupt-store
    /// policy); a transient failure falls back to memory and leaves the files
    /// alone.
    static func openPersistentOrDegrade(
        log: HLLogger,
        subsystem: String,
        openPersistent: () throws -> ModelContainer,
        persistentStoreURL: () -> URL?,
        discardCorrupt: (URL) -> Void,
        makeInMemory: () throws -> ModelContainer
    ) -> ModelContainer {
        do {
            return try openPersistent()
        } catch {
            let storeURL = persistentStoreURL()
            switch classifyOpenFailure(error, storeURL: storeURL) {
            case .transient:
                log.error(
                    "\(subsystem) store unavailable (transient, keeping it): \(LogSanitizer.redact(String(describing: error)))"
                )
                return recoveredInMemoryContainer(log: log, subsystem: subsystem, build: makeInMemory)
            case .corrupt:
                log.error(
                    "\(subsystem) store unreadable, attempting rebuild: \(LogSanitizer.redact(String(describing: error)))"
                )
                if let storeURL { discardCorrupt(storeURL) }
                do {
                    return try openPersistent()
                } catch {
                    log.error(
                        "\(subsystem) rebuild also failed, falling back to in-memory: \(LogSanitizer.redact(String(describing: error)))"
                    )
                    return recoveredInMemoryContainer(log: log, subsystem: subsystem, build: makeInMemory)
                }
            }
        }
    }

    /// The corrupt-store policy the four directory stores had before 1.2:
    /// remove the store's directory so the retry starts clean.
    static func removeStoreDirectory(of storeURL: URL) {
        try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent())
    }

    // MARK: - Corrupt-vs-unavailable classification

    /// Why a persistent store open failed, for the recovery ladder to decide
    /// between *fail-soft* (retry later, **destroy nothing**) and *move-aside*
    /// (rename the corrupt file so the data is recoverable forensically and a
    /// clean store can be created next time).
    enum StoreOpenFailure: Equatable {
        /// Transient / recoverable: the bytes are (almost certainly) fine, the
        /// store just could not be opened **right now** — most commonly a
        /// `BGProcessingTask` wake before first device unlock, where the
        /// `completeUntilFirstUserAuthentication`-protected SQLite file is
        /// unreadable, or a lock/permission hiccup. Deleting on this path is the
        /// G-9 bug: it irreversibly destroys un-synced writes that would have
        /// opened fine on the next foreground launch.
        case transient
        /// Genuine corruption: the file exists and is readable, but SwiftData /
        /// Core Data / SQLite rejects its contents (malformed db, incompatible
        /// schema with no migration path). Here the store cannot be salvaged in
        /// place — move it aside (rename, never `rm`) so a fresh store opens and
        /// the old bytes survive for post-mortem / manual recovery.
        case corrupt
    }

    /// Classify a persistent-store open failure as `transient` vs `corrupt`.
    ///
    /// Deliberately conservative — when in doubt, `transient`, so nothing is
    /// destroyed and the next open tries again:
    ///
    ///   * **No file on disk** → `transient`. Nothing to corrupt or move aside.
    ///   * **File present but unreadable** (sealed by data protection before
    ///     the first unlock, a permission or lock hiccup) → `transient`.
    ///   * **Not the app process** (a widget or intent extension) → `transient`.
    ///     The app may hold the same store open or be migrating it; only the
    ///     app moves a store aside.
    ///   * M7 (1.7) — **file readable** → `corrupt` only when the contents are
    ///     provably unreadable: SQLite reports corruption or "not a database"
    ///     (codes 11 and 26), or the file does not even start with the SQLite
    ///     header. Every other failure on a readable SQLite file (busy, full
    ///     disk, a schema a newer build wrote, an open racing a migration in
    ///     the other process) is `transient`: before, each of them moved every
    ///     waiting offline write into a file nobody reads.
    ///
    /// - Parameters:
    ///   - error: the error thrown by the persistent `ModelContainer` build.
    ///   - storeURL: the on-disk SQLite URL (may not exist yet).
    ///   - isAppProcess: `false` in an app extension.
    static func classifyOpenFailure(
        _ error: Error,
        storeURL: URL?,
        isAppProcess: Bool = ModelContainerRecovery.isAppProcess
    ) -> StoreOpenFailure {
        guard let storeURL else { return .transient }
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return .transient }
        // Probe readability: a data-protected file (sealed before first
        // unlock) throws on read. That is the transient BG-wake case.
        guard let handle = try? FileHandle(forReadingFrom: storeURL) else { return .transient }
        defer { try? handle.close() }
        let header: Data
        do {
            header = try handle.read(upToCount: sqliteHeader.count) ?? Data()
        } catch {
            return .transient
        }
        guard isAppProcess else { return .transient }
        if sqliteCodes(in: error).contains(where: corruptionCodes.contains) { return .corrupt }
        // Bytes that are not a SQLite database at all cannot be opened by any
        // build. An empty file is a store that was never written.
        if !header.isEmpty, header != sqliteHeader { return .corrupt }
        return .transient
    }

    /// `SQLite format 3\0`, the first 16 bytes of every SQLite database file.
    static let sqliteHeader = Data("SQLite format 3\u{0}".utf8)

    /// `SQLITE_CORRUPT` (11) and `SQLITE_NOTADB` (26).
    static let corruptionCodes: Set<Int> = [11, 26]

    /// Every SQLite result code the error or its underlying errors carry.
    static func sqliteCodes(in error: Error) -> [Int] {
        var codes: [Int] = []
        var next: NSError? = error as NSError
        var depth = 0
        while let current = next, depth < 8 {
            if current.domain == "NSSQLiteErrorDomain" { codes.append(current.code) }
            if let code = current.userInfo["NSSQLiteErrorDomain"] as? Int { codes.append(code) }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return codes
    }

    /// `false` inside an app extension (widget, intents, notification
    /// service): those never move a shared store aside.
    static var isAppProcess: Bool {
        !Bundle.main.bundlePath.hasSuffix(".appex")
    }

    /// Move a corrupt store **aside** (rename, never `rm`) so a clean store can
    /// be created on the next open while the original bytes survive for manual /
    /// forensic recovery. Renames the SQLite file and its `-wal` / `-shm`
    /// sidecars to a timestamped `<name>.corrupt-<epoch>.*` set. Best-effort:
    /// any per-file failure is logged and skipped (a partial move-aside is still
    /// strictly better than a destructive delete).
    ///
    /// - Returns: `true` if the primary store file was moved aside.
    @discardableResult
    static func moveAsideCorruptStore(at storeURL: URL, log: HLLogger, subsystem: String) -> Bool {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let base = storeURL.deletingPathExtension().lastPathComponent
        let dir = storeURL.deletingLastPathComponent()
        var movedPrimary = false
        let exts = ["sqlite", "sqlite-wal", "sqlite-shm"]
        for ext in exts {
            let src = dir.appendingPathComponent("\(base).\(ext)")
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = dir.appendingPathComponent("\(base).corrupt-\(stamp).\(ext)")
            do {
                try fm.moveItem(at: src, to: dst)
                if ext == "sqlite" { movedPrimary = true }
            } catch {
                log.error(
                    "\(subsystem): move-aside of \(ext) sidecar failed: \(LogSanitizer.redact(String(describing: error)))"
                )
            }
        }
        return movedPrimary
    }
}
