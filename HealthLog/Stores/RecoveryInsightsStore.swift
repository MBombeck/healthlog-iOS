import Foundation
import Observation

/// `@Observable` wrapper over `RecoveryInsightsRepository`. Hydrates the
/// Insights **Recovery** page and carries the HRV measure decision the HRV
/// page reads.
///
/// **Server-authoritative.** The family is the server's summaries; nothing
/// here recomputes a value.
@MainActor
@Observable
public final class RecoveryInsightsStore {
    /// The latest built family, or `nil` when the slice is gated, absent or has
    /// not loaded yet.
    public private(set) var family: RecoveryInsightsDTO?
    public private(set) var isLoading: Bool = false
    /// `true` once a load has completed at least once this session — lets the
    /// page tell "still loading" from "settled".
    public private(set) var hasSettledOnce: Bool = false
    /// `true` when the last load failed and there is no family to show. The
    /// page then offers a retry instead of claiming there is no data.
    public private(set) var loadFailed: Bool = false

    private let repo: RecoveryInsightsRepository

    public init(repo: RecoveryInsightsRepository) {
        self.repo = repo
    }

    /// `true` when at least one family type has a current reading.
    public var hasContent: Bool {
        family?.hasContent ?? false
    }

    /// What the page shows, derived from the family.
    public var layout: RecoveryPageLayout {
        RecoveryPageLayout(family: family)
    }

    /// The measure the page for `kind` shows. The HRV page shows the
    /// account's HRV measure (``HRVMeasureRule``): RMSSD whenever there is any,
    /// SDNN only without, and SDNN while the family has not loaded. Every other
    /// kind shows itself. `blocked` holds the kinds a switched-off module hides.
    public func displayKind(for kind: MetricKind, blocked: Set<MetricKind> = []) -> MetricKind {
        guard kind == .hrv else { return kind }
        return family?.hrvMeasure(blocked: blocked) ?? .hrv
    }

    /// The other HRV measure the page for `shown` leaves out although the
    /// account has readings of it: SDNN beside an RMSSD page. It keeps a page
    /// of its own, never a line in the RMSSD chart. `nil` on every other page.
    /// No module owns SDNN, so nothing switched off can hide it.
    public func otherHRVMeasure(besides shown: MetricKind) -> MetricKind? {
        guard shown == .hrvRMSSD, family?.hrvMeasuresWithReadings.contains(.hrv) == true else { return nil }
        return .hrv
    }

    /// Test-only: sets the family without a load. Internal, so only
    /// `@testable` consumers see it.
    func seedFamilyForTesting(_ value: RecoveryInsightsDTO?) {
        family = value
    }

    public func load() async {
        await load(forceRevalidate: false)
    }

    /// Pull-to-refresh: revalidates the family against the server.
    public func refresh() async {
        await load(forceRevalidate: true)
    }

    public func clearOnLogout() {
        family = nil
        loadFailed = false
        hasSettledOnce = false
    }

    private func load(forceRevalidate: Bool) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let answer = try await repo.fetch(forceRevalidate: forceRevalidate)
            // A load the sign-out cancelled leaves the cleared store alone.
            guard !Task.isCancelled else { return }
            family = answer
            loadFailed = false
        } catch {
            // Cut off (the view left, the account signed out) settles nothing:
            // the next account must find the store as `clearOnLogout()` left it.
            if Task.isCancelled || error is CancellationError || (error as? HLError) == .canceled { return }
            // Keep a family already on screen; only an empty page turns into
            // the retry face.
            loadFailed = family == nil
        }
        hasSettledOnce = true
    }
}
