import SwiftUI

/// The one word that the connection is gone, for the whole app: a band at the
/// top that names it and leaves again.
///
/// It lies over the bar of every page (``AuthenticatedShell``), so it does not
/// stay for as long as the network is away: the back button under it has to
/// work offline too. What a page shows from the last load says so itself, with
/// its age. A gap shorter than ``grace`` (a lift, the change from Wi-Fi to
/// mobile) is not worth a word.
///
/// The band is absent most of the time, so its reads hang on the stack around
/// it, which is always there: a `Group` that is still empty starts none, and
/// this banner never appeared for that reason.
public struct ReachabilityBanner: View {
    static let grace: Duration = .seconds(2)
    static let duration: Duration = .seconds(4)

    private let reachability: ReachabilityProviding
    /// Waits out ``grace`` and ``duration``; a test sets its own.
    private let wait: @MainActor (Duration) async throws -> Void
    /// Told of every change of ``isShown``; for tests.
    private let onChange: (Bool) -> Void
    @State private var isOnline: Bool = true
    @State private var isShown: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(reachability: ReachabilityProviding) {
        self.init(reachability: reachability, wait: { try await Task.sleep(for: $0) })
    }

    init(
        reachability: ReachabilityProviding,
        wait: @escaping @MainActor (Duration) async throws -> Void,
        onChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.reachability = reachability
        self.wait = wait
        self.onChange = onChange
    }

    public var body: some View {
        VStack(spacing: 0) {
            if isShown {
                bannerContent
            }
        }
        .task {
            // Drain the stream while the shell is on screen.
            for await online in await reachability.isOnlineStream {
                isOnline = online
            }
        }
        .task(id: isOnline) { await announce() }
    }

    private func announce() async {
        show(false)
        guard !isOnline else { return }
        try? await wait(Self.grace)
        guard !Task.isCancelled else { return }
        show(true)
        AccessibilityNotification.Announcement(String(localized: "Offline. Showing cached values.")).post()
        try? await wait(Self.duration)
        guard !Task.isCancelled else { return }
        show(false)
    }

    private func show(_ shown: Bool) {
        guard isShown != shown else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            isShown = shown
        }
        onChange(shown)
    }

    private var bannerContent: some View {
        HStack(spacing: HLSpace.sm) {
            Image(systemName: "wifi.slash")
                .accessibilityHidden(true)
            Text("Offline — showing cached values")
                .font(.hlCaption.weight(.semibold))
        }
        .foregroundStyle(HLText.primary)
        .padding(.horizontal, HLSpace.md)
        .padding(.vertical, HLSpace.sm)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(HLMaterialBackground(.regularMaterial))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Offline. Showing cached values."))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

#if DEBUG
    private final class _PreviewReach: ReachabilityProviding {
        let online: Bool
        init(online: Bool) {
            self.online = online
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { c in
                    c.yield(online)
                    c.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    #Preview("Offline") {
        VStack {
            ReachabilityBanner(reachability: _PreviewReach(online: false))
            Spacer()
        }
        .background(HLColor.background)
    }

    #Preview("Online") {
        VStack {
            ReachabilityBanner(reachability: _PreviewReach(online: true))
            Spacer()
        }
        .background(HLColor.background)
    }
#endif
