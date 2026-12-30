import Foundation

extension TimelineReadiness {
    /// The empty lanes the app can say something about and lead on from, in
    /// the server's order. A lane that only carries little is not one, and
    /// neither is a gap this build does not know.
    var emptyLanes: [TimelineGap] {
        lanes.filter { $0.status == "empty" }.compactMap { $0.gaps.lazy.compactMap(TimelineGap.init(rawValue:)).first }
    }
}

/// Why a lane is empty: one sentence and where to fill it.
enum TimelineGap: String, CaseIterable, Identifiable, Sendable {
    case valuesEmpty
    case lifeEventsEmpty
    case illnessEmpty
    case seizuresEmpty
    case vaccinationsEmpty
    case visitsEmpty
    case labsEmpty

    var id: String {
        rawValue
    }

    /// Where a tap leads.
    enum Target: Equatable, Sendable {
        /// The life-event form, right here.
        case addLifeEvent
        /// The connections in the settings: values come from there.
        case integrations
        case section(SidebarDestination)
    }

    var target: Target {
        switch self {
        case .valuesEmpty: .integrations
        case .lifeEventsEmpty: .addLifeEvent
        case .illnessEmpty: .section(.illness)
        case .seizuresEmpty: .section(.seizures)
        case .vaccinationsEmpty: .section(.vaccinations)
        case .visitsEmpty: .section(.visits)
        case .labsEmpty: .section(.labs)
        }
    }

    var symbol: String {
        switch self {
        case .valuesEmpty: "waveform.path.ecg"
        case .lifeEventsEmpty: TimelineWording.symbol(forLane: .life)
        case .illnessEmpty: TimelineWording.symbol(forLane: .illness)
        case .seizuresEmpty: TimelineWording.symbol(forLane: .seizures)
        case .vaccinationsEmpty: TimelineWording.symbol(forLane: .vaccinations)
        case .visitsEmpty: TimelineWording.symbol(forLane: .visits)
        case .labsEmpty: TimelineWording.symbol(forLane: .labs)
        }
    }

    /// The web's `timeline.readiness.gapLine.*`.
    var sentence: String {
        switch self {
        case .valuesEmpty: String(localized: "timeline.gaps.valuesEmpty")
        case .lifeEventsEmpty: String(localized: "timeline.gaps.lifeEventsEmpty")
        case .illnessEmpty: String(localized: "timeline.gaps.illnessEmpty")
        case .seizuresEmpty: String(localized: "timeline.gaps.seizuresEmpty")
        case .vaccinationsEmpty: String(localized: "timeline.gaps.vaccinationsEmpty")
        case .visitsEmpty: String(localized: "timeline.gaps.visitsEmpty")
        case .labsEmpty: String(localized: "timeline.gaps.labsEmpty")
        }
    }

    /// The web's `timeline.readiness.gap.*`: what to do about it.
    var step: String {
        switch self {
        case .valuesEmpty: String(localized: "timeline.gaps.step.valuesEmpty")
        case .lifeEventsEmpty: String(localized: "timeline.gaps.step.lifeEventsEmpty")
        case .illnessEmpty: String(localized: "timeline.gaps.step.illnessEmpty")
        case .seizuresEmpty: String(localized: "timeline.gaps.step.seizuresEmpty")
        case .vaccinationsEmpty: String(localized: "timeline.gaps.step.vaccinationsEmpty")
        case .visitsEmpty: String(localized: "timeline.gaps.step.visitsEmpty")
        case .labsEmpty: String(localized: "timeline.gaps.step.labsEmpty")
        }
    }
}
