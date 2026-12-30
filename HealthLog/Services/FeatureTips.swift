import SwiftUI
import TipKit

/// **#326: two hints at things the app can do outside its own screens.**
///
/// Each waits for the act it makes easier: the control after the fifth dose
/// confirmed by hand, the widget after the tenth blood pressure entered by
/// hand. TipKit counts, remembers what was closed and keeps it closed; the
/// look is Home's (``FeatureTipCard``).
///
/// The Focus filter has no hint: iOS tells an app about a Focus only once its
/// filter is set up, so there is no moment to hint at it.
enum FeatureTips {
    /// A hint was closed. The other one waits a week after it: Home draws the
    /// hints itself, and TipKit's own display frequency counts only what its
    /// `TipView` drew.
    static let closed = Tips.Event(id: "hl.tip.closed")

    @MainActor static let group = TipGroup(.firstAvailable) {
        DoseControlTip()
        BloodPressureWidgetTip()
    }

    /// At launch. Not in unit tests and not over fixtures: a hint would stand
    /// in their pictures.
    static func configure(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        guard environment["XCTestConfigurationFilePath"] == nil,
              !arguments.contains(where: { $0.hasPrefix("-uitest") }) else { return }
        do {
            try Tips.configure()
        } catch {
            HLLog.ui.warning("Feature tips are off: TipKit could not open its store.")
        }
    }

    /// A dose answered on one of the app's own screens.
    static func noteDose(_ status: IntakeStatus, outcome: MedicationsStore.WriteOutcome) {
        guard countsAsDoseByHand(status, outcome: outcome) else { return }
        Task { await DoseControlTip.taken.donate() }
    }

    static func countsAsDoseByHand(_ status: IntakeStatus, outcome: MedicationsStore.WriteOutcome) -> Bool {
        status == .taken && outcome.didLand
    }

    /// A reading the person entered (imports take another way).
    static func noteReading(_ kind: MetricKind) {
        guard kind == .bloodPressure else { return }
        Task { await BloodPressureWidgetTip.entered.donate() }
    }

    static func close(_ tip: any FeatureTip) {
        tip.invalidate(reason: .tipClosed)
        Task { await closed.donate() }
    }
}

/// A tip drawn as a row of Home's ask card.
protocol FeatureTip: Tip {
    var headline: String { get }
    var line: String { get }
}

extension FeatureTip {
    var title: Text {
        Text(verbatim: headline)
    }

    var message: Text? {
        Text(verbatim: line)
    }

    /// The row: a title, one line, one button.
    var ask: DailyAsk {
        DailyAsk(
            kind: "feature_tip",
            tier: "hint",
            itemKey: id,
            title: headline,
            body: line,
            actions: [.init(labelKey: "daily.action.ok", intent: "notice.close", href: nil)]
        )
    }
}

struct DoseControlTip: FeatureTip {
    static let taken = Tips.Event(id: "hl.tip.dose.taken")

    var id = "hl.tip.dose"
    /// What it counts; a test counts its own.
    var counted = Self.taken
    var closed = FeatureTips.closed

    var headline: String {
        String(localized: "tip.doseControl.title")
    }

    var line: String {
        String(localized: "tip.doseControl.body")
    }

    var rules: [Rule] {
        #Rule(counted) { $0.donations.count >= 5 }
        #Rule(closed) { $0.donations.donatedWithin(.week).count == 0 }
    }
}

struct BloodPressureWidgetTip: FeatureTip {
    static let entered = Tips.Event(id: "hl.tip.bloodPressure.entered")

    var id = "hl.tip.bloodPressure"
    /// What it counts; a test counts its own.
    var counted = Self.entered
    var closed = FeatureTips.closed

    var headline: String {
        String(localized: "tip.bloodPressureWidget.title")
    }

    var line: String {
        String(localized: "tip.bloodPressureWidget.body")
    }

    var rules: [Rule] {
        #Rule(counted) { $0.donations.count >= 10 }
        #Rule(closed) { $0.donations.donatedWithin(.week).count == 0 }
    }
}
