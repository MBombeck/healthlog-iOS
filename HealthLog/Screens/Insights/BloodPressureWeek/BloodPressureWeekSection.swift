import SwiftUI

/// **The blood pressure week on the blood pressure page** (#308): its
/// heading, the card, and the way to the single readings. No week, no
/// section: the page then looks as it always did. A week starts and ends
/// under "Advanced" (``BloodPressureWeekOption``).
struct BloodPressureWeekSection: View {
    let model: BloodPressureWeekModel
    /// Whether the reader may log the readings the week asks for.
    let mayLog: Bool
    /// Reads the week again after the capture sheet.
    let reload: @MainActor () async -> Void

    @Environment(\.appContainer) private var container
    @State private var isCapturing = false

    var body: some View {
        if let week = model.week {
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader("bpWeek.title", rank: .area) {
                    if let position = BloodPressureWeekWording.position(week) {
                        Text(verbatim: position)
                            .hlText(.note)
                            .monospacedDigit()
                    }
                }
                BloodPressureWeekCard(week: week, onCapture: mayLog ? { isCapturing = true } : nil)
                if week.hasReadings {
                    HLLinkButton("bpWeek.readings", destination: { BloodPressureWeekReadingsPage(week: week) })
                        .accessibilityIdentifier("bpWeek.readings")
                }
                if week.status == .completed, container?.moduleGate.isEnabled(.doctorReport) != false {
                    HLLinkButton("Doctor report", destination: { UnifiedSharingScreen() })
                        .accessibilityIdentifier("bpWeek.report")
                }
            }
            // The header keeps its 24 and 8 pt in this stack of the page's gap.
            .hlContainerGap(HLLayout.cardGap)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bpWeek.section")
            .sheet(isPresented: $isCapturing, onDismiss: { Task { await reload() } }, content: {
                MeasureSheetView(initialKind: .bloodPressure)
            })
        }
    }
}

/// The trailing control of the week's row under "Advanced": "Start" opens the
/// start sheet, "End" asks first.
struct BloodPressureWeekOption: View {
    let model: BloodPressureWeekModel

    @Environment(\.appContainer) private var container
    @State private var isStarting = false
    @State private var asksToEnd = false

    var body: some View {
        HLLinkButton(model.canStart ? "bpWeek.start" : "bpWeek.end") {
            if model.canStart { isStarting = true } else { asksToEnd = true }
        }
        .fixedSize()
        .disabled(model.isChanging)
        .accessibilityIdentifier(model.canStart ? "bpWeek.option.start" : "bpWeek.option.end")
        .sheet(isPresented: $isStarting) {
            BloodPressureWeekStartSheet { start, key in
                guard let api = container?.api else { return .failed }
                return await model.start(start, idempotencyKey: key, with: BloodPressureWeekRepository(api: api))
            }
        }
        .hlConfirmDestructive(
            Text("bpWeek.end.title"),
            isPresented: $asksToEnd,
            message: Text("bpWeek.end.message"),
            confirm: Text("bpWeek.end"),
            confirmIdentifier: "bpWeek.end.confirm"
        ) {
            guard let api = container?.api else { return }
            Task { await model.end(with: BloodPressureWeekRepository(api: api)) }
        }
    }
}

/// Reads the week for the blood pressure page: when it appears, after a blood
/// pressure reading came, went or changed, on the return to the app, and when
/// the time for a second reading has passed.
struct BloodPressureWeekLoad: ViewModifier {
    let isOpen: Bool
    let model: BloodPressureWeekModel
    let load: @MainActor () async -> Bool

    @Environment(MeasurementsStore.self) private var measurements: MeasurementsStore?

    func body(content: Content) -> some View {
        content
            .hlFreshTask(id: Key(isOpen: isOpen, readings: isOpen ? readings : [])) { await load() }
            .modifier(InsightsForegroundReload {
                guard isOpen else { return }
                _ = await load()
            })
            .task(id: model.week?.nextStep) {
                guard isOpen, let until = model.week?.nextStep?.until else { return }
                try? await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0) + 1))
                guard !Task.isCancelled else { return }
                _ = await load()
            }
    }

    /// The newest blood pressure readings the app holds. A week has at most a
    /// few a day, so a handful sees every change that matters now.
    private var readings: [Measurement] {
        Array((measurements?.recent ?? []).lazy.filter { $0.kind == .bloodPressure }.prefix(4))
    }

    private struct Key: Equatable {
        let isOpen: Bool
        let readings: [Measurement]
    }
}

extension InsightsMetricScreen {
    var bloodPressureWeekOpen: Bool {
        BloodPressureWeekGate.isOpen(kind: kind, featureKeys: serverFeatureKeys)
    }

    /// Whether the reader may start and end the week.
    var mayChangeBloodPressureWeek: Bool {
        BloodPressureWeekGate.mayChange(active: activeRecordAccess)
    }

    /// Whether the reader may log a reading for it.
    var mayLogBloodPressure: Bool {
        BloodPressureWeekGate.mayLog(active: activeRecordAccess)
    }

    /// The grant to a shared record; `nil` for the reader's own.
    private var activeRecordAccess: AccountAccessEntry? {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return nil }
        return user.accountAccess.active
    }

    /// Returns whether the read arrived (``LoadFreshness``).
    @discardableResult
    func loadBloodPressureWeek() async -> Bool {
        guard bloodPressureWeekOpen, let api = appContainer?.api else {
            bloodPressureWeek.clear()
            return true
        }
        return await bloodPressureWeek.load(from: BloodPressureWeekRepository(api: api))
    }
}
