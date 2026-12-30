import SwiftUI

/// **"Über mich" — the personal / static-self hub.**
///
/// One calm home for everything a user records *about themselves* as static
/// self-info: their profile basics (name + email), their **Körperdaten**
/// (height, biological sex, date of birth / age and — read-only, if already
/// loaded — the latest weight), the two static self-medical-history modules
/// (allergies + family history) and the health insurer.
///
/// **What the hub does NOT hold (v1.26.1 W-ABOUT-ME-RECONCILE).** The
/// condition/complaint journal (Beschwerden-Tagebuch) briefly lived here after
/// b220, but the operator clarified it is an ongoing symptom LOG, not static
/// self-info — so its front door moved back to the Mehr → Health & care section
/// next to Labs. `IllnessJournalScreen` + its `.illness` module gate are
/// unchanged; only the entry point left the hub. Allergies + family history STAY
/// (those ARE static self-medical info).
///
/// **This screen does NOT rebuild those modules.** It re-parents their entry
/// points: each history row is a `NavigationLink` into the unchanged
/// `AllergiesListScreen` / `FamilyHistoryListScreen`, pushed onto the same Mehr
/// `NavigationStack` this hub lives on. The row metadata (icon + localized
/// title/subtitle + `more.row.*` accessibility id) is reused verbatim from
/// `MoreScreen.Layout`, so any existing UI-test selector for e.g.
/// `more.row.allergies` still resolves (one navigation hop deeper).
///
/// **Server-first (no local PHI).** The profile header, the Körperdaten and the
/// Krankenkasse row are read straight from the app-wide `SettingsStore.profile`
/// (`GET /api/user/profile`) — no new fetch, no local persistence. The latest
/// weight is a *measurement*, not a profile field, so it is surfaced read-only
/// only when the app-wide `DashboardStore` already holds it (no extra fetch);
/// it is honestly absent otherwise. Editing the profile-backed attributes
/// (height / sex / DOB, name / insurer) stays where it already is — the "In
/// Profil bearbeiten" row presents the existing `EditProfileSheet`; this hub
/// never duplicates the edit UI.
struct AboutMeScreen: View {
    @Environment(SettingsStore.self) private var settingsStore
    /// Backs the relocated glucose-targets card.
    @Environment(DiabetesStore.self) private var diabetes
    /// v1.26.1 — read the app-wide dashboard state so the latest weight can be
    /// shown read-only WITHOUT a second fetch. Populated when the Home tab has
    /// resolved its metric states; absent (→ no weight row) otherwise.
    @Environment(DashboardStore.self) private var dashboardStore
    /// Gates the injection-sites door (see `showsInjectionSites`).
    @Environment(MedicationsStore.self) private var medications
    /// The emergency card's Wallet store (#193).
    @Environment(\.appContainer) private var container

    /// Presents the canonical profile editor (`EditProfileSheet`) so the
    /// read-only Körperdaten route to the ONE existing edit surface instead of
    /// duplicating any field UI here.
    @State private var showEditProfile = false

    /// In-flight latch for the diabetes toggle's optimistic PATCH.
    @State private var diabetesInFlight = false

    /// The re-parented static self-medical-history entry points the hub groups,
    /// in render order (Allergien → Familienanamnese). Reuses the canonical
    /// `MoreScreen.Layout` descriptors so icons + localized copy + accessibility
    /// ids stay single-sourced; the hub-presence test asserts on this list.
    ///
    /// v1.26.1 W-ABOUT-ME-RECONCILE — the condition journal was REMOVED from
    /// this list (it is an ongoing symptom log, not static self-info) and
    /// restored to the Mehr → Health & care section.
    static var hostedHistoryRows: [MoreScreen.Layout.Row] {
        [
            MoreScreen.Layout.allergiesRow,
            MoreScreen.Layout.familyHistoryRow
        ]
    }

    private var profile: UserProfile? {
        settingsStore.profile
    }

    /// Best-available display label: the chosen display name, else the full
    /// legal name, else nothing (the row then shows the empty placeholder).
    private var displayName: String? {
        profile?.displayName?.nonBlank ?? profile?.fullName?.nonBlank
    }

    var body: some View {
        HLPage {
            profileCard
            bodyDataCard
            if Self.showsInjectionSites(medications: medications.medications) {
                injectionSitesCard
            }
            historyCard
            // #280 — the facts the emergency card is made of.
            EmergencyProfileCard(recordID: container?.activeRecordID)
            // #193 — the emergency card in Apple Wallet, next to the
            // static self-medical info it is made of. Renders nothing
            // without the server's features key.
            if let wallet = container?.emergencyWalletStore {
                EmergencyWalletCard(store: wallet)
            }
            anamnesisCard
            glucoseTargetsCard
            insuranceCard
        }
        .navigationTitle("aboutMe.title")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("aboutMe.screen")
        // The editable attributes route to the ONE existing profile editor —
        // presented as a sheet exactly like every other edit surface.
        .sheet(isPresented: $showEditProfile) {
            EditProfileSheet()
        }
        .task {
            // Reuse the existing app-wide profile fetch — never a second one.
            if settingsStore.profile == nil {
                await settingsStore.load()
            }
            // The relocated diabetes flag, TTL-guarded by the store
            // (the same call the old Datenschutz-und-Sicherheit host made).
            await diabetes.refresh()
            // The injection-sites door is gated on `medications.medications`,
            // but this screen never loaded that store: only the Dashboard, the
            // Medications screen and the foreground pass populate it. Cold launch
            // → Mehr → Über mich therefore hid the door from exactly the users it
            // exists for. Same one-shot guard the Insights and Medications
            // screens use — an already-populated store is not re-fetched.
            if medications.medications.isEmpty { await medications.load() }
        }
        .modifier(EmergencyWalletLoad())
    }

    // MARK: - Profile

    /// **UI-Standard R4/R7 — die Fußnote ist ersatzlos gefallen.**
    /// Sie lautete „Name und E-Mail änderst du in den Einstellungen unter
    /// Profil." und war gleich doppelt falsch: der Weg ist drei Sprünge lang
    /// (Einstellungen → Konto → Karte „Profil" → Zeile → Sheet), und eine
    /// **E-Mail-Änderung gibt es in der App überhaupt nicht** (`EditProfileScreen`
    /// reicht `email` nur an den Avatar durch; `changeEmail`/`updateEmail`/
    /// `newEmail` finden nichts). R4: ein Wegweiser zu etwas, das es nicht gibt,
    /// wird gestrichen, nicht verlinkt — und für den Namen existiert der
    /// Absprung („In Profil bearbeiten") bereits auf diesem Bildschirm.
    private var profileCard: some View {
        HLCard("aboutMe.profile.title", layout: .rows) {
            infoRow(label: "aboutMe.profile.name", value: displayName)
            infoRow(label: "aboutMe.profile.email", value: profile?.email?.nonBlank)
        }
    }

    // MARK: - Körperdaten (static body attributes)

    /// The static body attributes the operator asked to surface here — height,
    /// biological sex, date of birth (+ derived age) and, read-only, the latest
    /// weight if the dashboard already holds it. All but weight are profile
    /// fields; the "In Profil bearbeiten" row routes the editable ones to the
    /// existing `EditProfileSheet` (no duplicated edit UI, server-first).
    ///
    /// **UI-Standard R4/R2 — was aus der Fußnote wurde.** Ihr erster Satz war
    /// derselbe Wegweiser wie auf der Profil-Karte und ist gefallen; die Zeile
    /// „In Profil bearbeiten" darunter *ist* der Absprung. Ihr zweiter Satz
    /// bleibt als einzige Aussage der Fußnote stehen: „Das Gewicht kommt aus
    /// deinen Messwerten." ist eine **Herkunfts**-Angabe und beantwortet
    /// genau die Frage, die der Editor sonst aufwirft — dort gibt es kein
    /// Gewichtsfeld, weil das Gewicht eine Messung ist und kein Profilwert.
    private var bodyDataCard: some View {
        // The weight's origin is said only when there is a weight
        // row it can be about.
        HLCard(
            "aboutMe.body.title",
            footer: latestWeightDisplay == nil ? nil : "aboutMe.body.footer",
            layout: .rows
        ) {
            infoRow(label: "aboutMe.body.height", value: heightDisplay)
            infoRow(label: "aboutMe.body.sex", value: sexDisplay)
            infoRow(label: "aboutMe.body.dateOfBirth", value: dateOfBirthDisplay)
            infoRow(label: "aboutMe.body.age", value: ageDisplay)
            // Latest weight is a measurement, not a profile field — shown only
            // when the app-wide dashboard already resolved it (no extra fetch).
            if let weight = latestWeightDisplay {
                infoRow(label: "aboutMe.body.weight", value: weight)
            }
            editInProfileRow
        }
    }

    /// Height from the profile: "%lld cm" on a metric account, "5 ft 11 in"
    /// on an imperial one (#115 P2 — the web converts this profile column the
    /// same way). Nil → empty placeholder. The editor still takes centimetres
    /// (see the P2 report, open points).
    private var heightDisplay: String? {
        guard let exact = profile?.heightCm, let cm = profile?.heightCmRounded else { return nil }
        if settingsStore.unitPreference == .imperial,
           let imperial = UnitPreferences.feetAndInches(fromCentimetres: exact)
        {
            return String(localized: "aboutMe.body.heightValue.imperial \(imperial.feet) \(imperial.inches)")
        }
        return String(format: String(localized: "aboutMe.body.heightValue"), cm)
    }

    /// Biological sex label (male / female / other). A nil / unspecified server
    /// value collapses to the empty placeholder rather than "Prefer not to say".
    private var sexDisplay: String? {
        switch GenderOption(serverValue: profile?.gender) {
        case .male: String(localized: "Male")
        case .female: String(localized: "Female")
        case .other: String(localized: "Other")
        case .unspecified: nil
        }
    }

    /// Date of birth rendered through the app-wide date-format preference.
    private var dateOfBirthDisplay: String? {
        profile?.dateOfBirth.map { Self.dateOfBirthText($0) }
    }

    /// Whole-year age derived from the date of birth. Nil when DOB is unset or
    /// (defensively) in the future.
    private var ageDisplay: String? {
        guard let dob = profile?.dateOfBirth, let years = Self.ageInYears(dob) else { return nil }
        return String(format: String(localized: "aboutMe.body.ageValue"), years)
    }

    /// The stored date of birth on the day it states in every zone
    /// (``CalendarDate``). Read in the device zone, a date stored at UTC
    /// midnight printed the day before west of UTC.
    nonisolated static func dateOfBirthText(
        _ stored: Date,
        accountTimeZone: TimeZone = ProfileDay.timeZone,
        calendar: Calendar = .current
    ) -> String {
        let day = CalendarDate.birthDay(ofStored: stored, accountTimeZone: accountTimeZone, calendar: calendar)
        return HLDateFormat.instantDate(day, style: .long, calendar: calendar)
    }

    /// Whole years from the stated birthday to `now`, counted in `calendar`.
    nonisolated static func ageInYears(
        _ stored: Date,
        now: Date = .now,
        accountTimeZone: TimeZone = ProfileDay.timeZone,
        calendar: Calendar = .current
    ) -> Int? {
        let birthday = calendar.startOfDay(
            for: CalendarDate.birthDay(ofStored: stored, accountTimeZone: accountTimeZone, calendar: calendar)
        )
        guard let years = calendar.wireDays.dateComponents([.year], from: birthday, to: now).year, years >= 0 else { return nil }
        return years
    }

    /// The most recent weight reading — read straight from the app-wide
    /// `DashboardStore` unified metric state (no new fetch). Formatted through
    /// the shared `MetricValueFormatter` so the value + unit honour the user's
    /// weight-unit preference exactly like every other surface. Nil when the
    /// dashboard hasn't resolved a weight value yet.
    private var latestWeightDisplay: String? {
        guard let measurement = dashboardStore.metricStates[.weight]?.latestMeasurement else { return nil }
        let units = settingsStore.unitPreferences
        let value = MetricValueFormatter.formattedValue(measurement, units: units)
        let suffix = MetricValueFormatter.unitSuffix(for: .weight, units: units)
        return "\(value) \(suffix)"
    }

    /// Routes the read-only body attributes to the ONE existing profile editor.
    ///
    /// **UI-Standard R8/R10** — war eine handgebaute Chevron-Zeile, obwohl
    /// dahinter ein *Sheet* aufgeht. `presents: .sheet` malt jetzt das
    /// `pencil`-Glyph: die Zeile verspricht damit genau das, was sie tut.
    private var editInProfileRow: some View {
        HLSettingsActionRow(
            icon: "square.and.pencil",
            title: "aboutMe.body.editInProfile",
            presents: .sheet
        ) {
            showEditProfile = true
        }
        .accessibilityIdentifier("aboutMe.body.editInProfile")
    }

    // MARK: - Injection sites

    /// The global injection-site deny-list is a statement about the
    /// user's own body and a standing preference, not a property of one
    /// medication: it lives with the Körperdaten. Same catalogue keys and the
    /// same destination as the door that closed the Medications tab
    /// and, before that, sat under Datenschutz und Sicherheit. The per-
    /// medication preference stays in the medication's own sheet
    /// (`InjectionSiteTrackingSection`); the site picker after logging an
    /// injection links here as well.
    private var injectionSitesCard: some View {
        HLCard(layout: .rows) { // One row, one heading: the row names its screen.
            HLSettingsActionRow(title: "Injection sites", presents: .push) {
                SettingsInjectionSitesScreen()
            }
            .accessibilityIdentifier("aboutMe.injectionSitesRow")
        }
    }

    /// The door renders only for a person the deny-list can do anything for:
    /// somebody with at least one injection medication (active or archived —
    /// an archived pen can be unarchived, and its site exclusions should be
    /// editable before that). Zero injection meds → no door, no explainer.
    static func showsInjectionSites(medications: [Medication]) -> Bool {
        medications.contains { $0.isInjection }
    }

    // MARK: - Static medical history (re-parented modules)

    /// **UI-Standard R2 (Tautologie)** — der Karten-Untertitel „Allergien und
    /// Familienanamnese." stand über genau den zwei Zeilen, die „Allergien" und
    /// „Familienanamnese" heißen. Reines Inhaltsverzeichnis, ersatzlos gefallen.
    private var historyCard: some View {
        HLCard("aboutMe.history.title") {
            // Allergies + family history carry no module gate (v1.25.0), so
            // every hosted row always renders.
            ForEach(Self.hostedHistoryRows, id: \.id) { row in
                historyRow(row)
            }
        }
    }

    /// A history row: symbol, title, the optional subtitle that narrows the
    /// title down ("Stoffe und Reaktionen" under "Allergien"), chevron.
    private func historyRow(_ row: MoreScreen.Layout.Row) -> some View {
        HLSettingsActionRow(
            icon: row.icon,
            title: LocalizedStringKey(row.title),
            subtitle: row.subtitle.map { LocalizedStringKey($0) },
            presents: .push
        ) {
            destination(for: row)
        }
        .accessibilityIdentifier(row.accessibilityIdentifier)
    }

    /// Maps a re-parented row descriptor to its unchanged destination screen.
    /// The screens are self-contained (no arguments, they read the
    /// `appContainer` from the environment the Mehr stack already provides).
    @ViewBuilder
    private func destination(for row: MoreScreen.Layout.Row) -> some View {
        switch row.id {
        case MoreScreen.Layout.allergiesRow.id:
            AllergiesListScreen()
        case MoreScreen.Layout.familyHistoryRow.id:
            FamilyHistoryListScreen()
        default:
            // Unreachable — `hostedHistoryRows` is the closed set above.
            EmptyView()
        }
    }

    // MARK: - Anamnese

    /// Front door to the effective-dated anamnesis facts (smoking / alcohol /
    /// shift work). It sits in this hub — next to allergies and family history
    /// — because those ARE the same class of static self-medical info, and
    /// because the three-hop route through Settings → Assistant → Coach would
    /// have buried it. The screen owns its own store; this card only pushes.
    ///
    /// **UI-Standard R2/R8** — der Karten-Untertitel zählte „Rauchen, Alkohol
    /// und Schichtarbeit" auf, direkt über der einzigen Zeile der Karte, die
    /// wortgleich „Rauchen, Alkohol, Schichtarbeit" heißt. Die tippbare Zeile
    /// ist die Heimat der Aussage, der Untertitel ist gefallen; die Zeile
    /// selbst ist jetzt die kanonische `HLSettingsActionRow(presents: .push)`
    /// statt einer handgebauten Chevron-Zeile.
    private var anamnesisCard: some View {
        // One row, one heading: "Anamnese" names the screen, the
        // three things it holds are the row's subtitle.
        HLCard {
            HLSettingsActionRow(
                icon: "smoke.fill",
                title: "anamnesis.title",
                subtitle: "anamnesis.aboutMe.subtitle",
                presents: .push
            ) {
                SettingsAnamnesisScreen()
            }
            .accessibilityIdentifier("aboutMe.row.anamnesis")
            LifeCircumstancesEntryRow()
        }
    }

    // MARK: - Glukose-Zielwerte

    /// **The glucose-targets card, moved here from Einstellungen →
    /// Datenschutz und Sicherheit**, where it had no business. „Ich habe
    /// Diabetes" is a static self-medical fact — this hub's exact subject,
    /// beside anamnesis, allergies and family history — and its one effect is
    /// which glucose reference bands the SERVER resolves (the tighter ADA
    /// goals when on; v1.18.6). iOS only surfaces the switch; the bands are
    /// applied server-side, never recomputed here. Same catalogue keys, same
    /// `DiabetesStore`, same optimistic-write semantics as before the move.
    private var glucoseTargetsCard: some View {
        let enabled = diabetes.hasDiabetes ?? false
        return HLCard("settings.diabetes.title") {
            HLSettingsToggleRow(
                title: "settings.diabetes.toggle_label",
                description: "settings.diabetes.toggle_caption",
                isOn: Binding(
                    get: { enabled },
                    set: { newValue in onDiabetesToggle(newValue, current: enabled) }
                ),
                isBusy: diabetesInFlight,
                isEnabled: !diabetesInFlight && diabetes.hasDiabetes != nil,
                accessibilityID: "aboutMe.diabetesToggle"
            )
            // 1.0.3 (1.4.1) — which guideline the tightened target bands follow.
            HLSourcesLink(topic: .glucoseTargets)
        }
    }

    private func onDiabetesToggle(_ newValue: Bool, current: Bool) {
        guard newValue != current else { return }
        Task {
            diabetesInFlight = true
            defer { diabetesInFlight = false }
            await diabetes.setHasDiabetes(newValue)
        }
    }

    // MARK: - Insurance

    /// **UI-Standard R4** — „Deine Krankenkasse pflegst du in den Einstellungen
    /// unter Profil." ist gefallen. Der Absprung dorthin existiert bereits auf
    /// diesem Bildschirm (Zeile „In Profil bearbeiten" in der Körperdaten-Karte);
    /// R4 verlangt an dieser Stelle deshalb ausdrücklich **nichts**.
    private var insuranceCard: some View {
        HLCard("aboutMe.insurance.title", layout: .rows) {
            // Krankenkasse — a REAL server-backed field (`insurerName` on
            // `GET/PATCH /api/user/profile`), so it is surfaced truthfully
            // read-only, never a fake placeholder. Reuses the "Health insurer"
            // key that already renders as "Krankenkasse" (de).
            infoRow(label: "Health insurer", value: profile?.insurerName?.nonBlank)
        }
    }

    // MARK: - Shared read-only row

    /// A read-only "label → value" row on the row grid. A missing value
    /// collapses to the short localized "Fehlt" in tertiary text.
    /// A read-only fact in the stat row of Server and sync diagnostics: the
    /// label and its value at the height of their text, not on the 60 pt grid
    /// of a control. A fact carries no symbol chip.
    private func infoRow(label: LocalizedStringKey, value: String?) -> some View {
        HLSettingsStatRow(
            label: Text(label),
            value: value ?? String(localized: "aboutMe.value.empty"),
            tint: value == nil ? HLText.tertiary : HLText.secondary
        )
    }
}

private extension String {
    /// Trimmed self, or `nil` when the trimmed string is empty — so a
    /// whitespace-only server value collapses to the empty placeholder.
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
