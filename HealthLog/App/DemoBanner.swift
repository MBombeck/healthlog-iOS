import SwiftUI

/// **"Demo data"**, one quiet line above every tab while the demonstration
/// runs (``DemoMode``). It says what is on screen; ending the demo lives in
/// More (``DemoEndSection``).
struct DemoBanner: View {
    static let identifier = "demo.banner"

    var body: some View {
        HStack(spacing: HLSpace.xs) {
            Image(systemName: "sparkles.rectangle.stack")
                .accessibilityHidden(true)
            Text("demo.banner")
        }
        .font(.hlCaption.weight(.semibold))
        .foregroundStyle(HLText.secondary)
        .padding(.vertical, HLSpace.xs)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(HLMaterialBackground(.regularMaterial))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(Self.identifier)
    }
}

extension View {
    /// The demo line above a tab's page. Set on each tab root (and the
    /// detail column of the sidebar layout), inside the tab, so the page's
    /// own stack moves down with it.
    ///
    /// A stack, not a `safeAreaInset`: the tab roots pull their large title
    /// up to the top edge of the list, so an inset line covered the titles.
    @ViewBuilder
    func hlDemoBanner() -> some View {
        if DemoMode.isActive {
            VStack(spacing: 0) {
                DemoBanner()
                self
            }
            .background(HLColor.background.ignoresSafeArea())
        } else {
            self
        }
    }
}

/// The More tab's first section while the demonstration runs: what the demo
/// is, and the way out. Ending it returns to the onboarding with nothing of
/// the demo left on the device.
struct DemoEndSection: View {
    @Environment(\.appContainer) private var container
    @State private var isEnding = false

    static let endButtonIdentifier = "more.demo.end"

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                Text("demo.more.body")
                    .font(.hlSubhead)
                    .foregroundStyle(HLText.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HLButton("demo.end", systemImage: "xmark.circle", variant: .secondary, isLoading: isEnding) {
                    guard let container, !isEnding else { return }
                    isEnding = true
                    Task {
                        await container.endDemo()
                        isEnding = false
                    }
                }
                .accessibilityIdentifier(Self.endButtonIdentifier)
            }
        } header: {
            HLSectionHeader("demo.more.title")
        }
        .hlFormRowSurface()
    }
}
