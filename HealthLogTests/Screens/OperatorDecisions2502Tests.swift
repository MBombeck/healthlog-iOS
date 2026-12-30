import Foundation
@testable import HealthLog
import Testing

/// **Four operator decisions, the last code block
/// before candidate 271.**
///
/// Each decision is pinned where it can actually break:
///
/// 1. **Score availability.** The Health Score is computed SERVER-SIDE
///    (`Math.round(mean(eligible pillars))`, composition resolved by the
///    health-score-config route) — iOS never recomputes and never reweights.
///    The client half of the decision is the availability gate and the hiding:
///    a digest without a score renders NO ring (the en-dash provisional face
///    dies), and a digest WITH a score renders it regardless of how narrow the
///    backing subset was. A one-input score IS that input's score — decided,
///    not a bug.
/// 2. **The painted „Eigene Auswahl" caption dies; the spoken provenance
///    survives.** The mark was `accessibilityHidden` and its statement rides
///    the ring's accessibility label — the operator's complaint is visual
///    overload, not the statement.
/// 3. **The avatar opens Konto**, and Edit Profile stays reachable inside
///    Konto exactly as today.
/// 4. **The two settings rows leave „Datenschutz und Sicherheit"** for their
///    honest homes: glucose targets to Über mich (static self-medical facts),
///    injection sites to the Medications tab.
///
/// Source contracts read line-comment-stripped source (a `//` line naming a
/// symbol is not the symbol) — the same rule 25-01 paid for.
@Suite("Phase 25-02 — four operator decisions (E-2026-08-29)")
struct OperatorDecisions2502Tests {
    // MARK: - 1. Score availability (zero inputs → no tile)

    /// A score backed by ONE pillar decodes and keeps its value untouched —
    /// the client imposes no breadth minimum of its own. The subset math is
    /// the server's; what iOS owes is to render whatever arrived.
    @Test("a one-input score is that input's score — the client refuses nothing")
    func aOneInputScoreIsThatInputsScore() throws {
        let payload = #"{"score":58,"band":"yellow","delta":null,"composition":["SLEEP"]}"#
        let score = try JSONDecoder().decode(HealthScore.self, from: Data(payload.utf8))
        #expect(score.score == 58)
        #expect(score.composition?.count == 1)
        #expect(score.displayBand == .yellow)
    }

    /// The today-typical composition renders unchanged — score, band and delta
    /// pass through exactly as the server resolved them.
    @Test("the today-typical composition is unchanged")
    func theTypicalCompositionIsUnchanged() throws {
        let payload = #"""
        {"score":82,"band":"green","delta":1,
         "composition":["BLOOD_PRESSURE","SLEEP","FITNESS","LIPIDS","ACTIVITY"]}
        """#
        let score = try JSONDecoder().decode(HealthScore.self, from: Data(payload.utf8))
        #expect(score.score == 82)
        #expect(score.delta == 1)
        #expect(score.displayBand == .green)
        #expect(score.composition?.count == 5)
    }

    // MARK: - 2. The caption

    /// The accessibility function the caption carried is NOT the painted text
    /// (that was `accessibilityHidden`); it is the sentence appended to the
    /// ring's accessibility label. It stays on the score surface.
    @Test("the spoken provenance survives the caption")
    func theSpokenProvenanceSurvivesTheCaption() throws {
        let hero = try Self.lineStrippedSource(Self.heroPath)
        #expect(hero.contains("chosenCompositionA11y"))
    }

    // MARK: - 3. The avatar

    /// The avatar's ONE sheet now presents Konto — the account area as it
    /// appears in Einstellungen — and no longer the bare profile editor.
    @Test("the dashboard avatar opens Konto")
    func theAvatarOpensKonto() throws {
        let toolbar = try Self.lineStrippedSource(Self.toolbarPath)
        #expect(
            toolbar.contains("SettingsAccountScreen(") && !toolbar.contains("EditProfileSheet("),
            "the dashboard avatar still opens the profile editor instead of Konto"
        )
        // 1.5 (Alex, 07.11.): the avatar sheet signs out, but resetting data
        // and deleting the account stay under Einstellungen > Konto only.
        #expect(toolbar.contains("SettingsAccountScreen(showsIrreversibleActions: false)"))
    }

    /// Edit Profile stays reachable from inside Konto exactly as today — the
    /// retarget adds a hop, it removes no surface.
    @Test("Konto keeps the profile editor reachable")
    func kontoKeepsTheProfileEditorReachable() throws {
        let konto = try Self.lineStrippedSource(Self.kontoPath)
        #expect(konto.contains("EditProfileSheet("))
        #expect(konto.contains("settings.account.profileRow"))
    }

    // MARK: - 4. The two settings rows

    /// Glucose targets (the „Ich habe Diabetes" toggle selecting the server's
    /// ADA bands) live on Über mich — beside anamnesis, allergies and family
    /// history — and nothing diabetes-shaped remains under Datenschutz und
    /// Sicherheit.
    @Test("the glucose targets live on Über mich")
    func glucoseTargetsLiveInAboutMe() throws {
        let aboutMe = try Self.lineStrippedSource(Self.aboutMePath)
        let advanced = try Self.lineStrippedSource(Self.advancedPath)
        #expect(
            aboutMe.contains("settings.diabetes.toggle_label") && !advanced.contains("DiabetesStore"),
            "the glucose targets still sit under Datenschutz und Sicherheit"
        )
    }

    /// The injection-site deny-list leaves Datenschutz und Sicherheit entirely.
    /// The half of this decision that named the *new* host has moved on:
    /// the door now sits in Über mich (pinned by `InjectionSitesPlacementTests`),
    /// because the deny-list describes the user's body, not one medication.
    @Test("the injection sites leave Datenschutz und Sicherheit")
    func injectionSitesLeaveDatenschutz() throws {
        let aboutMe = try Self.lineStrippedSource(Self.aboutMePath)
        let advanced = try Self.lineStrippedSource(Self.advancedPath)
        #expect(
            aboutMe.contains("SettingsInjectionSitesScreen(") && !advanced.contains("SettingsInjectionSitesScreen"),
            "the injection sites still sit under Datenschutz und Sicherheit"
        )
    }

    // MARK: - Pins (post-GREEN seams)

    /// The availability gate is the ONE seam the ring renders through:
    /// `nil` score → hidden (zero available inputs, no face, no explainer);
    /// any present score → passed through untouched, however narrow the
    /// server-side subset behind it. A one-input score is that input's score.
    @Test("availableScore hides on nil and passes any score untouched")
    @MainActor
    func availabilityGateHidesOnNilAndPassesAnyScore() {
        let empty = Self.digest(score: nil)
        #expect(TodayHeroCard.availableScore(empty) == nil)

        let one = DailyDigest.Score(value: 58, band: "yellow", delta: nil, configured: nil)
        #expect(TodayHeroCard.availableScore(Self.digest(score: one)) == one)

        let typical = DailyDigest.Score(value: 82, band: "green", delta: 1, configured: true)
        #expect(TodayHeroCard.availableScore(Self.digest(score: typical)) == typical)
    }

    private static func digest(score: DailyDigest.Score?) -> DailyDigest {
        DailyDigest(
            generatedAt: "2026-08-29T08:00:00Z",
            phase: "final",
            sleepPending: false,
            score: score,
            topSignal: nil,
            briefingLead: nil,
            line: "Ein ruhiger Tag.",
            worthALook: []
        )
    }

    // MARK: - Paths + helper

    static let heroPath = "HealthLog/Screens/Dashboard/TodayHeroCard.swift"
    static let toolbarPath = "HealthLog/Screens/Dashboard/DashboardProfileToolbar.swift"
    static let kontoPath = "HealthLog/Screens/Settings/Sub/SettingsAccountScreen.swift"
    static let aboutMePath = "HealthLog/Screens/AboutMe/AboutMeScreen.swift"
    static let advancedPath = "HealthLog/Screens/Settings/Sub/SettingsAdvancedScreen.swift"

    /// Source with `//`-comment lines removed (leading-trimmed). A doc comment
    /// naming a symbol is not the symbol — the half of the house rule these
    /// contracts need (same shape as 25-01's `lineStrippedSource`).
    static func lineStrippedSource(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }
}
