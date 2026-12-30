import SwiftUI
import WidgetKit

/// Settings, "Widgets and watch" (#371).
///
/// Shows one widget with the person's own values and says in a few lines how
/// widgets, controls and double tap are set up. The setup itself belongs to
/// the system, so there is nothing to switch here: every widget and control
/// carries its own settings where it stands.
struct SettingsWidgetsScreen: View {
    /// The widget's own data, read once: the page never loads anything.
    @State private var snapshot = WidgetSnapshotStore().read()

    var body: some View {
        HLSettingsPage(title: "settings.widgets.title") {
            preview
            HLCard("settings.widgets.phone") {
                rows([
                    .init("square.grid.2x2", "settings.widgets.home.title", "settings.widgets.home.detail"),
                    .init("lock", "settings.widgets.lock.title", "settings.widgets.lock.detail"),
                    .init("slider.horizontal.3", "settings.widgets.choose.title", "settings.widgets.choose.detail")
                ])
            }
            HLCard("Apple Watch", subtitle: "settings.widgets.watch.requirement") {
                rows([
                    .init("applewatch.watchface", "settings.widgets.face.title", "settings.widgets.face.detail"),
                    .init("switch.2", "settings.widgets.control.title", "settings.widgets.control.detail"),
                    .init("button.programmable", "settings.widgets.action.title", "settings.widgets.action.detail"),
                    .init("hand.tap", "settings.widgets.doubletap.title", "settings.widgets.doubletap.detail")
                ])
            }
        }
        .navigationTitle("settings.widgets.title")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.widgets")
    }

    /// The real widget block in the medium size, with the rings it starts
    /// with. Without data yet there is no card.
    @ViewBuilder
    private var preview: some View {
        if let snapshot {
            let modules = ModuleStateMirror()
            let size = WidgetRingsView.reference(.medium)
            HLCard("settings.widgets.rings", subtitle: "settings.widgets.rings.subtitle") {
                WidgetRingsView(
                    items: WidgetRingBoard.homeRings(snapshot, isModuleOn: modules.isEnabled).map {
                        WidgetRingBoard.item($0, snapshot: snapshot, words: .settingsPreview, now: .now)
                    },
                    look: .sideBySide,
                    size: .medium,
                    style: WidgetRingStyle(tint: .fullColor, surface: .healthScore, opensPages: false)
                )
                .aspectRatio(size.width / size.height, contentMode: .fit)
                .frame(maxWidth: size.width)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("settings.widgets.preview")
        }
    }

    private struct Step: Identifiable {
        let symbol: String
        let title: LocalizedStringKey
        let detail: LocalizedStringKey

        init(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) {
            self.symbol = symbol
            self.title = title
            self.detail = detail
        }

        var id: String {
            symbol
        }
    }

    private func rows(_ steps: [Step]) -> some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            ForEach(steps) { step in
                SettingsExplainerRow(symbol: step.symbol, title: step.title, detail: step.detail)
            }
        }
    }
}

extension WidgetRingWords {
    /// The words of the preview. The rings bring their own names; the steps
    /// are never among the rings a widget starts with.
    static var settingsPreview: WidgetRingWords {
        WidgetRingWords(
            names: [.health: String(localized: "widget.ring.name.health")],
            today: String(localized: "today"),
            lastNight: String(localized: "widget.ring.last_night"),
            noValue: String(localized: "widget.ring.no_value"),
            noGoal: "",
            notToday: String(localized: "insights.derived.scoreRing.notToday"),
            ofGoal: { $0 },
            stepsSpoken: { total, _ in total },
            ownSelection: String(localized: "widget.health_score.configured")
        )
    }
}
