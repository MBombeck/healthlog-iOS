import SwiftUI

/// `/settings/modules` — per-user feature-module switchboard (#30 / v1.18.1 §4).
///
/// Lists every **user-toggleable** module with an optimistic toggle backed by
/// `PATCH /api/auth/me/modules` through ``ModuleGate``. Most keys are
/// default-ON; `nutrients` and `mcp` are the two genuine opt-ins (`optIn: true`
/// server-side).
///
/// DELEGATED modules (cycle / coach) are intentionally **not** offered here —
/// the server `422 modules.invalid`s a PATCH naming them (their state is owned
/// by other resolvers). The three CORE domains (weight / blood pressure /
/// pulse) are named in the card's subtitle; they are server
/// `CORE_DOMAIN_KEYS`, not modules, so they have no toggle to offer.
///
/// Server-first: the displayed value is ``ModuleGate.isEnabled(_:)`` (default-on
/// when the server map is absent). A toggle snaps optimistically, then the PATCH
/// confirms; a non-retriable failure reverts the row and surfaces the alert.
///
/// **This screen is where a module that is off says why.** The More
/// tab keeps HIDING the rows of switched-off modules (a tab full of dead rows
/// explaining themselves would be worse than a short one), so the explanation
/// has to live somewhere a person can reach: here. Every offered module stays
/// listed whatever its state, and a module the viewer cannot switch — the
/// operator turned it off instance-wide, or the sharing grant they are inside
/// does not cover it — shows the server's own sentence
/// (``ModuleGate/offReason(_:)``) in place of its subtitle, with the switch
/// visible but inert. Before A-7 that row offered a switch that would have
/// moved nothing.
struct SettingsModulesScreen: View {
    @Environment(\.appContainer) private var container

    @State private var inFlight: Set<ModuleKey> = []
    @State private var showError = false

    var body: some View {
        HLPage {
            toggleableCard
        }
        .navigationTitle("Modules")
        .navigationBarTitleDisplayMode(.inline)
        .hlAcknowledgeAlert("Could not update modules. Please try again.", isPresented: $showError)
    }

    /// UI-Standard R2 — der Karten-Subtitle („Jeder Schalter blendet die
    /// zugehörigen Bildschirme, Kacheln und Erinnerungen ein oder aus.")
    /// erzählte die Schalter darunter nach und stand außerdem wortgleich in
    /// der Hub-Zeile „Optionale Funktionen ein- oder ausschalten". Gefallen.
    private var toggleableCard: some View {
        // Which domains are always on is this card's subtitle; the
        // "Always on" card held nothing but that sentence.
        HLCard(
            "Optional features",
            subtitle: "Weight, blood pressure and pulse are always available."
        ) {
            ForEach(SettingsModulesScreen.offeredKeys(modules: container?.moduleGate.modules)) { key in
                moduleToggleRow(key)
            }
        }
    }

    /// The modules offered as toggles: user-toggleable keys only — excludes the
    /// DELEGATED (cycle/coach) keys the server would `422`. Since Build 2 / 2.6
    /// this includes `medications`, `environment`, `mentalHealth` and `mcp`.
    /// Not offered: a module the app has no surface for
    /// (``ModuleKey/withoutAppSurface``).
    static let offeredKeys: [ModuleKey] = ModuleKey.allCases.filter {
        $0.isUserToggleable && !ModuleKey.withoutAppSurface.contains($0)
    }

    /// The toggles for this server's module map: ``offeredKeys`` without the
    /// opt-in modules the map does not name (``ModuleKey/offeredOnlyWhenNamed``),
    /// which an older server would refuse.
    static func offeredKeys(modules: [String: Bool]?) -> [ModuleKey] {
        offeredKeys.filter { key in
            !ModuleKey.offeredOnlyWhenNamed.contains(key) || modules?[key.wireKey] != nil
        }
    }

    private func moduleToggleRow(_ key: ModuleKey) -> some View {
        // Observe the gate map so the toggle reflects a 403-driven flip too.
        let gate = container?.moduleGate
        _ = gate?.modules
        _ = gate?.moduleAccess // Re-render when the reasons change too.
        let isOn = gate?.isEnabled(key) ?? true
        let busy = inFlight.contains(key)
        // Audit A-7 (fix round 1) — one seam, and it resolves the state itself.
        // This row is the one place a reason becomes a locked switch, so it must
        // obey the same "the boolean wins on a disagreement" rule the reason
        // sentence obeys; reading the raw map here bypassed it.
        let row = SettingsModulesScreen.rowPresentation(gate: gate, key: key)
        return HLSettingsToggleRow(
            title: key.displayTitle,
            // A module the viewer cannot switch replaces its
            // marketing subtitle with the reason it is off. `disabled` (the
            // viewer's own switch) keeps the subtitle: the row is simply off.
            description: row.reasonKey.map { LocalizedStringKey($0) } ?? key.displaySubtitle,
            isOn: Binding(
                get: { isOn },
                set: { newValue in toggle(key, to: newValue) }
            ),
            isBusy: busy,
            isEnabled: !busy && gate != nil && row.isSwitchOffered,
            accessibilityID: "settings.modules.toggle.\(key.rawValue)"
        )
    }

    /// **Audit A-7 (fix round 1) — the seam the screen and the tests share.**
    ///
    /// The resolution used to live at the call site, so a test could hand
    /// ``rowPresentation(for:)`` a state it had reconciled itself and stay green
    /// over a screen that read the RAW map. Both halves — which state a row
    /// presents, and how it presents it — now sit behind one function, and the
    /// suite asserts through it.
    @MainActor
    static func rowPresentation(gate: ModuleGate?, key: ModuleKey) -> RowPresentation {
        rowPresentation(for: gate?.reconciledAccessState(key))
    }

    /// **How one switchboard row reads, given the server's verdict.**
    ///
    /// Pure and `nonisolated` so the rule can be asserted without a view: the
    /// screen's whole A-7 behaviour is this function plus the two fields it
    /// returns.
    ///
    /// - `nil` state (server < v1.38.15, or the key is not in the map) and
    ///   `enabled` / `disabled` → exactly today's row: the module subtitle, an
    ///   interactive switch.
    /// - `not_granted` / `unavailable` / an unknown future state → the switch
    ///   stays VISIBLE but disabled (a missing row is what A-7 is about), and
    ///   the reason takes the subtitle's place.
    nonisolated static func rowPresentation(for state: ModuleAccessState?) -> RowPresentation {
        guard let state, !state.offersSwitch else {
            return RowPresentation(reasonKey: nil, isSwitchOffered: true)
        }
        return RowPresentation(reasonKey: state.offReasonKey, isSwitchOffered: false)
    }

    /// The two things a module's access state changes about its row.
    struct RowPresentation: Equatable, Sendable {
        /// Catalogue key of the reason sentence, or `nil` to keep the module's
        /// own subtitle.
        let reasonKey: String?
        /// Whether the switch stays interactive.
        let isSwitchOffered: Bool
    }

    private func toggle(_ key: ModuleKey, to newValue: Bool) {
        guard let gate = container?.moduleGate else { return }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        Task {
            let ok = await gate.setEnabled(key, enabled: newValue)
            inFlight.remove(key)
            if !ok {
                showError = true
                return
            }
            // The nutrients module drives a HealthKit read of the
            // Dietary* catalog types, which are deliberately kept OUT of the
            // always-on onboarding sheet. Request their read-authorization
            // lazily the moment the module is switched ON (never before), then
            // kick a first sync so the 30-day backfill starts immediately.
            if key == .nutrients, newValue {
                try? await container?.healthKit?.requestNutrientAuthorizationIfNeeded()
                await container?.nutrientDailySync?.triggerNutrientSync()
            }
        }
    }
}

// MARK: - Module display metadata

extension ModuleKey {
    /// Localized switchboard row title. Catalog keys live in
    /// `Localizable.xcstrings` (de + en).
    var displayTitle: LocalizedStringKey {
        switch self {
        case .cycle: "Cycle tracking"
        case .mood: "Mood"
        case .sleep: "Sleep"
        case .glucose: "Blood glucose"
        case .workouts: "Workouts"
        case .recovery: "Recovery"
        case .labs: "labs.list.title"
        case .achievements: "Achievements"
        case .coach: "AI coach"
        case .insights: "Insights overview"
        case .doctorReport: "Doctor report"
        case .illness: "illness.journal.title"
        case .inboundDocuments: "Documents"
        case .nutrients: "Nutrients"
        case .medications: "Medications"
        case .environment: "environment.list.title"
        case .mentalHealth: "more.mentalWellbeing.title"
        case .mcp: "MCP connector"
        case .vaccinations: "settings.modules.vaccinations.title"
        case .timeline: "settings.modules.timeline.title"
        case .seizures: "settings.modules.seizures.title"
        case .imaging: "imaging.title"
        }
    }

    /// Localized switchboard row subtitle — `nil` where the row title already
    /// carries the whole statement.
    ///
    /// **UI-Standard R2/R6 — die dritte der drei parallel gepflegten
    /// Erklärtabellen, und die einzige, die bleibt.** Neun Zeilen sind gefallen,
    /// weil sie ihren eigenen Titel umformulierten: „Zyklus-Tracking" →
    /// „Zykluskalender, Phasen und Vorhersagen.", „Stimmung" → „Tägliche
    /// Stimmungserfassung und Analyse.", „Schlaf" → „Schlafdauer und
    /// -qualität.", „Blutzucker" → „Blutzuckerwerte und Trends.", „Workouts",
    /// „Laborwerte", „Erfolge", „Krankheitstagebuch", „Medikamente".
    ///
    /// Stehen bleibt, was der Titel **nicht** sagt: eine Aufzählung, die den
    /// Umfang eingrenzt (Erholung, Mental Health), eine Herkunft (Nährstoffe,
    /// Umfeld), ein Ausgabeformat (Arztbericht), eine Voreinstellung, die
    /// zugleich eine Datenschutz-Zusage ist (Nährstoffe/MCP, Klasse D) oder
    /// eine Datenweitergabe-Aussage (Dokumente, MCP — Klasse D, unangetastet).
    var displaySubtitle: LocalizedStringKey? {
        switch self {
        case .cycle, .mood, .sleep, .glucose, .workouts, .labs, .achievements, .illness, .medications:
            nil
        case .recovery: "Strain, training load and autonomic charge."
        case .coach: "On-device and AI coaching."
        case .insights: "AI summaries and wellness scores."
        case .doctorReport: "PDF report and FHIR export for your doctor."
        // `illness` + `inboundDocuments` are DEFAULT-ON server-side (registry
        // v1.29.1, no `optIn` marker). The "Off by default" tail these two
        // carried until Build 2 / 2.6 was simply wrong. `nutrients` and `mcp`
        // are the genuinely opt-in ones (`optIn: true`).
        case .inboundDocuments: "Store doctor's letters, lab reports and scans — encrypted and searchable."
        case .nutrients: "Vitamins, minerals, water and caffeine from Apple Health."
        case .environment: "Weather and daylight context for your readings."
        case .mentalHealth: "WHO-5, PHQ-9 and GAD-7 check-ins."
        case .mcp: "settings.modules.mcp.subtitle"
        case .vaccinations: "settings.modules.vaccinations.subtitle"
        case .timeline: "settings.modules.timeline.subtitle"
        case .seizures: "settings.modules.seizures.subtitle"
        case .imaging: "settings.modules.imaging.subtitle"
        }
    }
}
