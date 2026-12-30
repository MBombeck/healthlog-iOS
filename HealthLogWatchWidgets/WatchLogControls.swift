import AppIntents
import SwiftUI
import WidgetKit

// **#371 — the watch's own controls**, for Control Center, the Smart Stack
// and the Action button of Apple Watch Ultra. The iPhone's "Log" and "Mood"
// controls open the iPhone app, and the system offers no such control on the
// watch. "Next dose taken" does not open it, so the system offers that one
// here by itself and carries it out on the iPhone: it has no twin below.

enum WatchControlKind {
    static let log = "dev.healthlog.app.watch.control.log"
    static let medications = "dev.healthlog.app.watch.control.medications"
}

@available(watchOS 26.0, *)
struct WatchLogControlConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Log"

    /// Works at once without a choice.
    @Parameter(title: "What do you want to log?", default: .bloodPressure)
    var choice: WatchLogChoice
}

@available(watchOS 26.0, *)
struct WatchLogControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: WatchControlKind.log, intent: WatchLogControlConfiguration.self) { configuration in
            ControlWidgetButton(action: OpenWatchLogIntent(target: configuration.choice)) {
                Label {
                    Text(configuration.choice.controlTitle)
                } icon: {
                    Image(systemName: configuration.choice.symbol)
                }
            }
        }
        .displayName("Log")
        .description("Opens the entry you choose. Nothing is saved until you confirm it.")
    }
}

@available(watchOS 26.0, *)
struct WatchMedicationsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WatchControlKind.medications) {
            ControlWidgetButton(action: OpenWatchMedicationsIntent()) {
                Label("Open medications", systemImage: "pills.fill")
            }
        }
        .displayName("Open medications")
        .description("Opens today's medications.")
    }
}

extension WatchLogChoice {
    /// A verb, because the control stands alone and must not read as a value.
    var controlTitle: LocalizedStringResource {
        switch self {
        case .bloodPressure: "Log blood pressure"
        case .weight: "Log weight"
        case .glucose: "Log glucose"
        case .pulse: "Log pulse"
        case .mood: "Log mood"
        }
    }
}
