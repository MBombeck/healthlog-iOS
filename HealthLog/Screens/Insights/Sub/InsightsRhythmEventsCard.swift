import SwiftUI

/// The **Device health notifications** card on the Insights
/// overview, the iOS twin of the web `RhythmEventsCard`
/// (`src/components/insights/rhythm-events-card.tsx`).
///
/// **What it renders.** A timeline of the on-device notifications the user's
/// wearable (Apple Watch / Withings ScanWatch) already produced + synced —
/// irregular-rhythm / high-HR / low-HR / walking-steadiness /
/// breathing-disturbance / hypertension / low cardio fitness — each with the DEVICE's own verdict surfaced
/// verbatim ("Your device flagged …"), plus a permanent, non-dismissible
/// regulatory disclaimer.
///
/// **Regulatory framing (LOAD-BEARING — do NOT soften).** This is AWARENESS /
/// SCREENING of the DEVICE's own certified decision, never a HealthLog
/// diagnosis. iOS shows ONLY the classification RESULT; it never re-classifies,
/// never implies HealthLog produced the assessment, never shows a waveform. The
/// disclaimer copy is lifted VERBATIM from the server/web copy contract
/// (`ios-coord/v1.10.0-server-to-ios-ingestion.md §2`, web catalog
/// `insights.rhythmEvents.disclaimer`) and is a permanent part of the surface —
/// no dismiss affordance.
///
/// **Self-suppression.** When there are no events the whole card renders
/// NOTHING (`EmptyView`) — never an empty / alarming shell. The data gate lives
/// in `RhythmEventsStore.events` (empty on `hasEvents:false` / 404 / 422 /
/// error).
///
/// **Monochrome + no glass.** Content card = `HLCard` over `HLSurface.secondary`,
/// `HLText.*` only; color carries no signal here. Reduce-motion-gated entrance.
struct InsightsRhythmEventsCard: View {
    /// The device-event rows (newest first). Empty → the card self-suppresses.
    let events: [RhythmEventsDTO.Event]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Self-suppress: no events → nothing. Calm doctrine, web parity
        // (`if (!data.hasEvents) return null`).
        let events = events.filter(Self.isNameable)
        if !events.isEmpty {
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader("Device health notifications", rank: .area)
                HLCard {
                    VStack(alignment: .leading, spacing: HLSpace.md) {
                        ForEach(events) { event in
                            DeviceEventRow(event: event)
                        }
                        if events.contains(where: { $0.type == "HYPERTENSION_EVENT" }) {
                            HypertensionNoticeNote()
                        }
                        DeviceEventsDisclaimer()
                        // 1.0.3 (App Review 1.4.1) — the device maker's own
                        // documentation for the detections listed above.
                        HLSourcesLink(topic: .ecgRhythm)
                    }
                }
            }
            .hlContainerGap(HLLayout.cardGap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(reduceMotion ? .identity : .opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("insights.rhythmEvents")
        }
    }

    // MARK: - Row label

    /// Composes the row's combined VoiceOver label so the device attribution is
    /// spoken too ("… Recorded by Withings.").
    nonisolated static func accessibilityLabel(label: String, verdict: String?, source: String?) -> String {
        var parts = [label]
        if let verdict { parts.append(verdict) }
        if let source { parts.append(String(localized: "Recorded by \(source)")) }
        return parts.joined(separator: ". ")
    }

    // MARK: - Type → label / verdict / symbol (web parity)

    /// `nonisolated static` so the resolvers are unit-testable off the main
    /// actor. Localized strings resolve through the catalog (EN source + DE).
    /// `nil` for a type this build cannot name: the row then leads with the
    /// device's verdict and is left out without one.
    nonisolated static func eventLabel(for type: String) -> String? {
        switch type {
        case "IRREGULAR_RHYTHM_NOTIFICATION": String(localized: "Irregular rhythm notification")
        case "HIGH_HEART_RATE_EVENT": String(localized: "High heart rate notification")
        case "LOW_HEART_RATE_EVENT": String(localized: "Low heart rate notification")
        case "WALKING_STEADINESS_EVENT": String(localized: "Walking steadiness alert")
        case "BREATHING_DISTURBANCE_EVENT": String(localized: "Breathing disturbance during sleep")
        case "HYPERTENSION_EVENT": String(localized: "Hypertension notification")
        case "LOW_CARDIO_FITNESS_EVENT": String(localized: "Low cardio fitness notification")
        default: ServerName.measurement(type)
        }
    }

    /// Whether a row has words for the event.
    nonisolated static func isNameable(_ event: RhythmEventsDTO.Event) -> Bool {
        eventLabel(for: event.type) != nil || verdictLabel(for: event.classification) != nil
    }

    /// The device's verdict for a classification code, or `nil` when the row
    /// carried no classification. Verbatim from the copy contract.
    nonisolated static func verdictLabel(for classification: String?) -> String? {
        guard let classification else { return nil }
        switch classification {
        case "IRREGULAR": return String(localized: "Your device flagged a possible irregular rhythm.")
        case "NOT_DETECTED": return String(localized: "Your device did not flag an irregular rhythm.")
        case "INCONCLUSIVE": return String(localized: "Your device could not make a reading.")
        case "LOW": return String(localized: "Your device flagged low walking steadiness.")
        case "VERY_LOW": return String(localized: "Your device flagged very low walking steadiness.")
        case "LOW_FITNESS": return String(localized: "Your device flagged low cardio fitness.")
        case "FIRED": return String(localized: "Your device flagged this event.")
        default: return nil
        }
    }

    /// Honest device attribution for an event row, or `nil` when neither a
    /// device model nor a recognised ingest source is present (then the row
    /// carries no source qualifier rather than a blank "·").
    ///
    /// A concrete `deviceType` wins (it names the actual wearable, e.g.
    /// "Apple Watch" / "ScanWatch") since the device IS the producer of the
    /// verdict; otherwise the ingest `source` token resolves through the
    /// canonical `SourcePriorityRow.displayLabel(forSource:)` so "WITHINGS"
    /// reads "Withings" and "APPLE_HEALTH" reads "Apple Health" — the SAME
    /// labels the measurements/source-priority surfaces use. The raw `MANUAL`
    /// / `IMPORT` synthetic sources are suppressed: a device-flagged cardiac
    /// event never originates from a manual entry, so attributing one would be
    /// misleading.
    nonisolated static func sourceLabel(for source: String?, deviceType: String?) -> String? {
        if let deviceType, !deviceType.isEmpty { return deviceType }
        guard let source, !source.isEmpty else { return nil }
        switch source.uppercased() {
        case "MANUAL", "IMPORT": return nil
        default: return SourcePriorityRow.localizedLabel(forSource: source)
        }
    }

    /// SF Symbol per event type (mono glyph; mirrors the web lucide mapping).
    nonisolated static func symbol(for type: String) -> String {
        switch type {
        case "IRREGULAR_RHYTHM_NOTIFICATION": "waveform.path.ecg"
        case "HIGH_HEART_RATE_EVENT", "LOW_HEART_RATE_EVENT": "heart.fill"
        case "WALKING_STEADINESS_EVENT": "figure.walk"
        case "BREATHING_DISTURBANCE_EVENT": "wind"
        case "HYPERTENSION_EVENT", "LOW_CARDIO_FITNESS_EVENT": "heart.text.square"
        default: "waveform.path.ecg"
        }
    }
}

/// One notification of the person's device: what it was, the device's own
/// verdict, when it came and which device sent it. Shared by the card above
/// and the page of a single notification (``DeviceEventsBlock``).
struct DeviceEventRow: View {
    let event: RhythmEventsDTO.Event
    /// On a page that names the notification in its title the row leads with
    /// the time instead of saying the name again.
    var leadsWithDay = false

    var body: some View {
        let ownLabel = InsightsRhythmEventsCard.eventLabel(for: event.type)
        let ownVerdict = InsightsRhythmEventsCard.verdictLabel(for: event.classification)
        let label = ownLabel ?? ownVerdict ?? ""
        let verdict = ownLabel == nil && !leadsWithDay ? nil : ownVerdict
        let when = HLDateFormat.dateTime(event.occurredAt)
        // The ingest source attributed to the DEVICE that produced the alert
        // (Apple Watch via Apple Health, Withings ScanWatch, …). The server
        // emits the SAME irregular-rhythm event type regardless of source, so
        // attribution is the only honest signal of WHICH device decided — a
        // Withings-sourced AFib/ECG event must read "Withings", never blank.
        let sourceLabel = InsightsRhythmEventsCard.sourceLabel(for: event.source, deviceType: event.deviceType)
        // The row's sizes (title 15 semibold, detail 12, symbol column),
        // but the verdict keeps a line of its own and wraps: a device's
        // verdict is shown whole, never cut at the line end.
        HStack(alignment: .top, spacing: HLRowMetrics.gap) {
            HLRowGlyph(symbol: InsightsRhythmEventsCard.symbol(for: event.type))
            VStack(alignment: .leading, spacing: HLRowMetrics.labelSpacing) {
                Text(verbatim: leadsWithDay ? when : label)
                    .hlText(.rowTitle)
                if let verdict {
                    // The device's verdict, verbatim. Framed as the device's
                    // decision ("Your device flagged …"), never HealthLog's.
                    Text(verdict)
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("insights.rhythmEvents.verdict")
                }
                footLine(when: when, sourceLabel: sourceLabel)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(InsightsRhythmEventsCard.accessibilityLabel(
            label: leadsWithDay ? when : label,
            verdict: verdict,
            source: sourceLabel
        ))
    }

    /// When it came and which device sent it: "…, Withings" / "…, Apple
    /// Watch". It qualifies the event without competing with the verdict. U5:
    /// a comma joins the two, no middle dot.
    @ViewBuilder
    private func footLine(when: String, sourceLabel: String?) -> some View {
        if !leadsWithDay || sourceLabel != nil {
            HStack(spacing: HLSpace.xs) {
                if !leadsWithDay {
                    Text(verbatim: sourceLabel == nil ? when : when + ",")
                }
                if let sourceLabel {
                    Text(sourceLabel)
                        .accessibilityIdentifier("insights.rhythmEvents.source")
                }
            }
            .hlText(.footnote)
        }
    }
}

/// The foot of every list of device notifications, on the card's own edge: no
/// inset box inside the card and no `info.circle` that opened nothing.
/// Permanent, no way to dismiss it.
struct DeviceEventsDisclaimer: View {
    var body: some View {
        // VERBATIM copy contract — `insights.rhythmEvents.disclaimer`.
        Text(
            // swiftlint:disable:next line_length
            "These are alerts your device produced using its own built-in detection. They are shown here for your awareness only. This is not a medical assessment by HealthLog, and HealthLog does not diagnose any condition. If a notification concerns you, talk to your doctor."
        )
        .hlText(.note)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("insights.rhythmEvents.disclaimer")
    }
}
