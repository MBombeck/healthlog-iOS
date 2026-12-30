import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// The Coach's cards and chips in the app's building blocks: the provenance
/// capsule reads as one line, and the reworked cards still draw.
@MainActor
@Suite("E-P3 coach: provenance badge and card forms")
struct EP3CoachPresentationTests {
    #if canImport(SpeziChat)
        @Test("the provenance badge joins metric, window and count with commas")
        func provenanceTitleJoinsParts() {
            let model = ProvenanceChipModel(metricToken: "pulse", windowToken: "last7days", count: 12)
            let pulse = String(localized: "insights.coach.metric.pulse")
            let week = String(localized: "insights.coach.window.last7days")
            #expect(ProvenanceChip.title(model) == "\(pulse), \(week), n=12")
            // A name this build does not have is never shown raw.
            #expect(CoachProvenanceLabels.metric("ep3_unknown") == nil && CoachProvenanceLabels.window("ep3_unknown") == nil)
        }

        @Test("a window-only provenance badge has no stray separator")
        func provenanceTitleWindowOnly() {
            let model = ProvenanceChipModel(metricToken: "", windowToken: "last7days", count: nil)
            #expect(ProvenanceChip.title(model) == String(localized: "insights.coach.window.last7days"))
        }
    #endif

    @Test("the reworked coach card and suggestion chip draw")
    func cardsRender() {
        let views: [AnyView] = [
            AnyView(CoachReengageCard {}),
            AnyView(AskCoachSuggestionChip(text: "How is my sleep?", icon: "moon.zzz.fill") {})
        ]
        for view in views {
            let renderer = ImageRenderer(content: view.frame(width: 360))
            renderer.scale = 1
            #expect(renderer.uiImage != nil)
        }
    }
}
