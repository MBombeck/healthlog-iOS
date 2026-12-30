import SwiftUI

/// Root of the watch app: a paged TabView across the three wrist tasks the
/// companion is for — confirm today's medication intakes, quick-log a mood, and
/// quick-capture a manual measurement (weight / blood pressure / glucose /
/// pulse). Each funnels through the phone's existing server-first write path.
struct WatchRootView: View {
    @Environment(WatchConnectivityClient.self) private var client

    /// The selected page. Set by the complication links and by the controls
    /// (#371), so a tap opens the matching task.
    @State private var navigator = WatchNavigator.shared
    @Environment(\.scenePhase) private var scenePhase

    /// The pages of the modules the account has switched on (#368).
    private var tabs: [WatchTab] {
        [
            client.snapshot.isModuleOn(WatchSnapshot.medicationsModule) ? .medications : nil,
            client.snapshot.isModuleOn(WatchSnapshot.moodModule) ? .mood : nil,
            .measure
        ].compactMap(\.self)
    }

    var body: some View {
        TabView(selection: $navigator.tab) {
            if tabs.contains(.medications) {
                WatchMedicationsView()
                    .tabItem { Label("Medications", systemImage: "pills.fill") }
                    .tag(WatchTab.medications)
            }
            if tabs.contains(.mood) {
                WatchMoodView()
                    .tabItem { Label("Mood", systemImage: "face.smiling") }
                    .tag(WatchTab.mood)
            }
            WatchMeasureView()
                .tabItem { Label("Log", systemImage: "plus.circle") }
                .tag(WatchTab.measure)
        }
        .onOpenURL { navigator.open($0) }
        .sheet(item: $navigator.page) { page in
            switch page {
            case let .ring(kind): WatchRingView(kind: kind)
            case let .value(id): WatchValueView(choice: id)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { navigator.returned() }
        }
        // The choice for a dose is on its page.
        .onChange(of: client.requestedChoice, initial: true) { _, dose in
            if dose != nil { navigator.open(.medications) }
        }
        // A page that is switched off opens the first one there is.
        .onChange(of: navigator.tab, initial: true) { stayOnPages() }
        .onChange(of: tabs) { stayOnPages() }
        // Last, so the page over the tabs has it too.
        .environment(navigator)
    }

    private func stayOnPages() {
        if !tabs.contains(navigator.tab) { navigator.tab = tabs[0] }
    }
}

/// Calm, single-message state for syncing / signed-out / all-done — never an
/// empty box (matches the app's self-suppress-empty doctrine).
struct WatchMessageState: View {
    let title: LocalizedStringKey
    var systemImage: String = "applewatch"

    var body: some View {
        VStack(spacing: HLSpace.sm) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(LAColor.textSecondary)
            Text(title)
                .font(.hlFootnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(LAColor.textSecondary)
        }
        .padding(HLSpace.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
