import Foundation
import SwiftUI

/// Server-URL entry step.
///
/// Self-hosted-only. There is no managed-cloud product and
/// the bundled default host is a private instance
/// that must NOT be teased/offered to other users. The screen is therefore
/// a clean URL entry: the user types the address of their own HealthLog
/// instance. There is no default-instance chip, no pre-fill, and no
/// cloud/standard framing — the field starts empty with a neutral
/// placeholder.
///
/// **Infra note (unchanged):** the bundled default host
/// (`AppEnvironment.productionBaseURL`) and its
/// SPKI cert-pin set stay exactly as before. This change is copy/IA only —
/// it does not touch the pinned host, the `webcredentials:` associated
/// domain, or the bundled URL. The default host is no longer surfaced as a
/// user-facing affordance; the operator (and any self-hoster) types it
/// manually if they want it.
///
/// **Trust-boundary acknowledgement (H-2 carry-over from v0.6.2.9):**
/// when the user enters a host into the editor, the successful probe does
/// not auto-persist. Instead we present a modal sheet that names the host
/// and forces an explicit confirmation before the URL is written to
/// Keychain. This applies to every typed host (including the bundled
/// default if typed manually) — the rule is path-driven, not host-driven.
///
/// Validation runs inline; an optional health-probe against
/// `GET /api/auth/registration-status` (un-authenticated route — see
/// M2-A11 § 4.3) confirms the host is actually reachable before either
/// the trust-boundary sheet or the direct Keychain write fires.
///
/// **Persistence:** writes the chosen URL to Keychain under
/// `KeychainKey.serverURL`, and the access headers next to it, once the user
/// confirms the host. The next request issued by APIClient picks both up
/// through `AppContainer.reloadEnvironment()`, called right before the flow
/// moves on to the auth step.
///
/// **Draft:** what is typed here lives in the container's
/// `OnboardingDraftStore` until then, in memory only. The privacy shield
/// rebuilds the window whenever the scene goes inactive (a password manager,
/// the app switcher), and the address and header values must be waiting when
/// the user comes back.
struct ServerURLStep: View {
    let onContinue: () -> Void

    /// **Warum diese Frage jetzt kommt.**
    ///
    /// Normalerweise leer: der Titel trägt den Schritt (STANDARD R1/R5). Gesetzt
    /// wird sie nur dort, wo der Nutzer die Frage sonst nicht einordnen könnte —
    /// wenn eine bestehende, angemeldete Installation nach einem Update plötzlich
    /// ohne Adresse dasteht. Kategorie R2 „Leerzustand": sie sagt, warum die
    /// Fläche leer ist und was sie füllt.
    var notice: LocalizedStringKey?

    @Environment(\.appContainer) private var container

    /// Only without a container (previews); otherwise the container's draft.
    @State private var fallbackDraft = OnboardingDraftStore()
    @State private var probeState: ProbeState = .idle
    @State private var validationError: AppEnvironment.URLValidationError?
    /// Set when a probe succeeds — gates the trust-boundary sheet (H-2
    /// carry-over). `nil` during normal idle / probing states.
    @State private var trustBoundaryURL: IdentifiableURL?
    /// audit 02 · C-2 — the last syntactically-valid URL the user tried, kept
    /// when the reachability probe FAILS so the "Continue anyway" affordance can
    /// proceed with it. The server requirement stays intact (the URL must still
    /// validate); only the reachability ping stops being a hard block, so a
    /// momentarily-offline server no longer traps the user (SWR/Outbox reconcile
    /// once connectivity returns). Cleared whenever the URL text changes.
    @State private var lastValidatedURL: URL?
    @FocusState private var urlFocused: Bool
    /// The address a link just put into the field, so filling it in does not
    /// clear the check that runs on it.
    @State private var linkedAddress: String?
    /// A server behind Cloudflare Access or Pangolin rejects the
    /// probe below unless its headers are set, so they are offered here, before
    /// the first request, and not only in Settings. Folded away under
    /// "Advanced"; the probe sends them from the draft, and they are stored
    /// with the address when the user confirms the host.
    @State private var accessHeadersError: String?
    /// "Try without a server" is starting the demonstration.
    @State private var demoStarting = false
    @State private var demoFailed = false

    static let tryDemoIdentifier = "onboarding.tryDemo"

    enum ProbeState: Equatable {
        case idle
        case probing
        case reachable
        /// The server answered 503: it is starting. Offered a retry.
        case starting
        case unreachable(String)
    }

    private var draft: OnboardingDraftStore {
        container?.onboardingDraft ?? fallbackDraft
    }

    private var form: Binding<ServerAddressDraft> {
        Binding(get: { draft.server }, set: { draft.server = $0 })
    }

    var body: some View {
        HLOnboardingPage {
            VStack(alignment: .leading, spacing: HLSpace.lg) {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    Text("onboarding.serverurl.title")
                        .hlOnboardingTitle()
                    Text("onboarding.serverurl.subtitle")
                        .font(.hlBody)
                        .foregroundStyle(HLText.secondary)
                }
                .padding(.top, HLSpace.xxl)
                .padding(.horizontal, HLSpace.xl)

                if let notice {
                    Text(notice)
                        .font(.hlSubhead)
                        .foregroundStyle(HLText.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, HLSpace.xl)
                        .accessibilityIdentifier("onboarding.serverurl.notice")
                }

                // Self-hosted-only: the URL editor is the
                // single foreground path. No default-instance chip, no
                // pre-fill, no cloud/standard framing. The user types the
                // address of their own HealthLog instance.
                VStack(spacing: HLSpace.md) {
                    customURLEditor
                    ServerLinkIntake(onText: { text in Task { await adopt(linkText: text) } })
                    advancedToggle
                    if draft.server.showsAdvanced {
                        ServerAccessHeadersEditor(rows: form.headerRows, onChange: {
                            accessHeadersError = nil
                            // A probe answered without these headers says
                            // nothing about the server with them.
                            probeState = .idle
                        })
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        if let accessHeadersError {
                            HLFormErrorText(accessHeadersError)
                                .accessibilityIdentifier(ServerAccessHeadersEditor.errorIdentifier)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    // App Review and anyone without a server of their own: the
                    // whole app on an invented account, entirely on this device.
                    // Under the address card, so the keyboard the field raises
                    // never covers it.
                    if demoFailed {
                        HLFormErrorText(String(localized: "onboarding.serverurl.tryDemo.failed"))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    HLLinkButton("onboarding.serverurl.tryDemo", systemImage: "play.circle") {
                        Task { await startDemo() }
                    }
                    .disabled(demoStarting || probeState == .probing)
                    .accessibilityIdentifier(Self.tryDemoIdentifier)
                }
                .padding(.horizontal, HLSpace.lg)
                .onAppear {
                    // Filled from what is stored once per run; a
                    // later visit (back from the sign-in step, or the window
                    // rebuilt by the privacy shield) keeps the user's edits.
                    if !draft.server.isSeeded, let container {
                        let rows = ServerAccessHeadersEditor.rows(
                            from: ServerAccessHeaders.load(keychain: container.keychain)
                        )
                        // Kein eingebauter Host wird angeboten oder vorbelegt. Was
                        // vorbelegt wird, ist ausschliesslich die BEREITS von diesem
                        // Nutzer eingetragene Adresse — R1: wer sich vertippt hat,
                        // soll den Tippfehler korrigieren koennen statt die ganze
                        // Adresse blind neu zu tippen. Nur beim ersten Mal (noch
                        // nichts hinterlegt) bleibt das Feld leer.
                        let address = AppEnvironment.currentBaseURL(keychain: container.keychain)?.absoluteString
                        draft.server = ServerAddressDraft(
                            address: draft.server.address.isEmpty ? (address ?? "") : draft.server.address,
                            // Already configured: show it rather than hide it.
                            showsAdvanced: draft.server.showsAdvanced || !rows.isEmpty,
                            headerRows: draft.server.headerRows.isEmpty ? rows : draft.server.headerRows,
                            isSeeded: true
                        )
                    }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        urlFocused = true
                    }
                }

                if let err = validationError {
                    inlineError(text: errorMessage(for: err))
                }
                if case let .unreachable(msg) = probeState {
                    inlineError(text: msg)
                }
                if probeState == .starting {
                    startingNotice
                }
                // audit 02 · C-2 — offline tolerance: a failed reachability
                // probe no longer hard-blocks. The user keeps a valid, typed
                // server URL and may proceed anyway; the app syncs once the
                // server is reachable again (SWR/Outbox). Still routed through
                // the trust-boundary sheet so the host is explicitly confirmed.
                if showsOfflineProceed, let staged = lastValidatedURL {
                    VStack(alignment: .leading, spacing: HLSpace.xs) {
                        Text("onboarding.serverurl.offline.hint")
                            .font(.hlCaption)
                            .foregroundStyle(HLText.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HLLinkButton("onboarding.serverurl.continueAnyway") {
                            trustBoundaryURL = IdentifiableURL(url: staged)
                        }
                        .accessibilityIdentifier("onboarding.serverURLContinueAnyway")
                    }
                    .padding(.horizontal, HLSpace.xl)
                }
                if case .reachable = probeState, trustBoundaryURL == nil {
                    HStack(spacing: HLSpace.sm) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(HLColor.statusOK)
                        Text("Server reachable.")
                            .font(.hlSubhead)
                            .foregroundStyle(HLText.primary)
                    }
                    .padding(.horizontal, HLSpace.xl)
                }

                Spacer(minLength: HLSpace.lg)

                VStack(spacing: HLSpace.sm) {
                    HLButton(
                        "Continue",
                        icon: "arrow.right",
                        variant: .primary,
                        size: .large,
                        isLoading: probeState == .probing
                    ) {
                        Task { await commit(urlString: draft.server.address) }
                    }
                    .accessibilityIdentifier("onboarding.serverURLContinue")
                }
                .padding(.horizontal, HLSpace.xl)
                .padding(.bottom, HLSpace.xxxl)
            }
        }
        .background(HLColor.background)
        .sheet(item: $trustBoundaryURL) { target in
            TrustBoundarySheet(
                url: target.url,
                onConfirm: {
                    Task { await persistAndContinue(url: target.url) }
                },
                onCancel: {
                    // User backed out. Reset probe state so the user sees
                    // a clean editor; do NOT clear the typed URL string —
                    // they may want to correct a typo instead of starting
                    // from scratch.
                    trustBoundaryURL = nil
                    probeState = .idle
                }
            )
            .hlSheetPresentation(.standard)
        }
    }

    /// Whether the offline "Continue anyway" affordance should show, per the
    /// pure `allowsOfflineProceed` invariant.
    private var showsOfflineProceed: Bool {
        let probeFailed = if case .unreachable = probeState { true } else { false }
        return Self.allowsOfflineProceed(probeFailed: probeFailed, hasValidatedURL: lastValidatedURL != nil)
    }

    /// audit 02 · C-2 — decides whether onboarding should offer an offline
    /// "Continue anyway" path. `true` when a reachability probe FAILED but the
    /// user has a syntactically valid URL staged. The server requirement stays
    /// (a valid URL is still required); only the reachability ping stops being a
    /// hard block, so a momentarily-offline server never traps the user. Pure +
    /// static so the "no hard block on reachability" invariant is unit-pinned.
    static func allowsOfflineProceed(probeFailed: Bool, hasValidatedURL: Bool) -> Bool {
        probeFailed && hasValidatedURL
    }

    private var customURLEditor: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                Text("Address")
                    .font(.hlCaption)
                    .foregroundStyle(HLText.secondary)
                TextField(String(localized: "onboarding.serverurl.placeholder"), text: form.address)
                    .accessibilityIdentifier("onboarding.serverCustom")
                    .focused($urlFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .font(.hlHeadline)
                    .foregroundStyle(HLText.primary)
                    .padding(HLSpace.md)
                    .background(HLColor.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: HLRadius.sm, style: .continuous))
                    .onChange(of: draft.server.address) { _, address in
                        let filledByLink = address == linkedAddress
                        linkedAddress = nil
                        guard !filledByLink else { return }
                        validationError = nil
                        probeState = .idle
                        lastValidatedURL = nil
                    }
                Text(String(localized: "https:// is added automatically. Self-signed certificates are currently not supported."))
                    .font(.hlCaption)
                    .foregroundStyle(HLText.secondary)
            }
        }
    }

    /// A centred text link under the address card; the editor
    /// unfolds beneath it. Most people never need it, so it stays one quiet
    /// word until tapped.
    private var advancedToggle: some View {
        HLLinkButton("Advanced", isExpanded: draft.server.showsAdvanced) {
            // Unfolding hands the screen to the editor; the keyboard would
            // otherwise cover what just opened.
            if !draft.server.showsAdvanced { urlFocused = false }
            withAnimation(.easeInOut(duration: 0.25)) { draft.server.showsAdvanced.toggle() }
        }
        .accessibilityIdentifier("onboarding.serverURLAccessHeaders")
    }

    /// The server is starting: the sentence and a retry, nothing
    /// about a wrong address.
    private var startingNotice: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            inlineError(text: String(localized: "Your server is starting up. Try again in a moment."))
            HLButton(HLControlWord.retry.key, variant: .secondary) {
                Task { await commit(urlString: draft.server.address) }
            }
            .accessibilityIdentifier("onboarding.serverURLRetry")
            .padding(.horizontal, HLSpace.xl)
        }
    }

    private func inlineError(text: String) -> some View {
        HStack(spacing: HLSpace.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(HLColor.statusBad)
            Text(text)
                .font(.hlSubhead)
                .foregroundStyle(HLColor.statusBad)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, HLSpace.xl)
    }

    private func errorMessage(for err: AppEnvironment.URLValidationError) -> String {
        switch err {
        case .empty: String(localized: "onboarding.serverurl.error.empty")
        case .malformed: String(localized: "onboarding.serverurl.error.malformed")
        case .missingHost: String(localized: "onboarding.serverurl.error.missingHost")
        case .insecureScheme: String(localized: "Only https:// is supported (no http://).")
        }
    }

    /// Confirms the user's choice. Validates the entered URL, runs the
    /// reachability probe, then raises the trust-boundary sheet so the user
    /// explicitly confirms the host before it is persisted. Persistence +
    /// `onContinue` happen only after the user confirms the boundary.
    ///
    /// - Parameter urlString: The host the user typed. Every host — including
    ///   the bundled default if typed manually — goes through the same
    ///   boundary sheet; the rule is path-driven, not host-driven, so the
    ///   user never gets silently-different behaviour based on what they typed.
    /// Starts the demonstration (``AppContainer/enterDemo()``). On success
    /// the sign-in phase moves on and the start page replaces the onboarding.
    @MainActor
    private func startDemo() async {
        guard let container, !demoStarting else { return }
        demoStarting = true
        demoFailed = false
        urlFocused = false
        let started = await container.enterDemo()
        demoStarting = false
        demoFailed = !started
    }

    /// A pasted or scanned link: its server goes into the field and through
    /// the same check and confirmation as a typed one. An invite in it waits in
    /// the draft until the user confirms that server.
    private func adopt(linkText: String) async {
        guard probeState != .probing else { return }
        urlFocused = false
        validationError = nil
        lastValidatedURL = nil
        probeState = .idle
        do {
            let link = try ServerLink(parsing: linkText)
            draft.server.link = link
            if draft.server.address != link.address {
                linkedAddress = link.address
                draft.server.address = link.address
            }
            await commit(urlString: link.address)
        } catch {
            validationError = error as? AppEnvironment.URLValidationError ?? .malformed
        }
    }

    private func commit(urlString: String) async {
        let url: URL
        do {
            url = try AppEnvironment.validate(serverURLString: urlString)
        } catch let err as AppEnvironment.URLValidationError {
            validationError = err
            return
        } catch {
            validationError = .malformed
            return
        }
        // The probe sends the headers from the draft; nothing is
        // stored before the user confirms the host. An invalid list
        // stops here, next to its fields.
        let headers: [ServerAccessHeader]
        do {
            headers = try ServerAccessHeaders.normalized(ServerAccessHeadersEditor.headers(from: draft.server.headerRows))
        } catch {
            accessHeadersError = ServerAccessHeadersEditor.saveFailureMessage(for: error)
            draft.server.showsAdvanced = true
            return
        }
        probeState = .probing
        let reachable = await probe(url: url, headers: headers)
        switch reachable {
        case .reachable:
            probeState = .reachable
            // Every typed host gets the trust-boundary sheet so the user
            // explicitly confirms what they connect to before it is persisted.
            trustBoundaryURL = IdentifiableURL(url: url)
        case .starting:
            probeState = .starting
        case let .unreachable(reason):
            probeState = .unreachable(reason)
            // Stash the valid URL so "Continue anyway" can proceed offline
            // (audit 02 · C-2 — server required, reachability ping non-blocking).
            lastValidatedURL = url
        case .probing, .idle:
            // Impossible by construction; treat as failure.
            probeState = .unreachable(String(localized: "onboarding.serverurl.probe.unknown"))
        }
    }

    /// Writes the access headers and the resolved URL to Keychain, reloads the
    /// app environment, and advances the flow. Called from the trust-boundary
    /// sheet's confirm CTA, the moment the draft becomes the configuration.
    @MainActor
    private func persistAndContinue(url: URL) async {
        if let container {
            do {
                try ServerAccessHeaders.save(
                    ServerAccessHeadersEditor.headers(from: draft.server.headerRows),
                    keychain: container.keychain
                )
            } catch {
                accessHeadersError = ServerAccessHeadersEditor.saveFailureMessage(for: error)
                draft.server.showsAdvanced = true
                trustBoundaryURL = nil
                probeState = .idle
                return
            }
            do {
                // A different server is a server switch: the previous
                // server's credentials and account data go with it.
                try await container.adoptServerAddressFromSignIn(url)
            } catch {
                probeState = .unreachable(
                    String(format: String(localized: "onboarding.serverurl.saveFailed"), error.localizedDescription)
                )
                trustBoundaryURL = nil
                return
            }
        }
        draft.applyLinkedInvite(confirmed: url)
        trustBoundaryURL = nil
        onContinue()
    }

    /// Live health-probe — un-authenticated `GET /api/auth/registration-status`
    /// (per M2-A11 § 4.3). Uses the shared pinned probe session
    /// (`URLSession.healthLogProbeSession`) so a managed-host candidate
    /// is SPKI-checked against the bundled pin set before we persist
    /// it to Keychain — see H-2. Self-hosted hosts fall back to default
    /// server-trust validation. Short-timeout, no caching.
    private func probe(url: URL, headers: [ServerAccessHeader]) async -> ProbeState {
        // Transport + cert-pinning extracted to
        // `ServerReachabilityProbe` (Services layer). The View only maps
        // the typed outcome onto its own localized copy.
        let outcome = await ServerReachabilityProbe().probe(
            url: url,
            userAgent: "HealthLog-iOS-Onboarding/1",
            accessHeaders: headers
        )
        return Self.probeState(for: outcome)
    }
}

extension ServerURLStep {
    /// The typed probe outcome as this step's state and copy. Pure, so the
    /// sentence a 503 produces is unit-pinned.
    static func probeState(for outcome: ServerReachabilityProbe.Outcome) -> ProbeState {
        switch outcome {
        case .malformedURL:
            .unreachable(String(localized: "onboarding.serverurl.probe.expandFailed"))
        case .reachable:
            .reachable
        case .notHealthLogServer:
            .unreachable(String(localized: "onboarding.serverurl.probe.notHealthLog"))
        case .serverStarting:
            .starting
        case let .unexpectedStatus(code):
            .unreachable(String(format: String(localized: "onboarding.serverurl.probe.status"), code))
        case let .redirectedToOtherHost(host):
            .unreachable(
                String(
                    localized: "The server forwarded to \(host). If it sits behind Cloudflare Access or Pangolin, set up the access headers first."
                )
            )
        case .nonHTTPResponse:
            .unreachable(String(localized: "onboarding.serverurl.probe.nonHTTP"))
        case let .transportFailure(description):
            .unreachable(String(format: String(localized: "onboarding.serverurl.probe.transport"), description))
        }
    }
}

/// Modal sheet shown after a successful probe of a typed server URL.
/// Forces an explicit trust-boundary acknowledgement before the host is
/// persisted to Keychain — v0.6.2.9 H-2 audit recommendation 2, landed in
/// v0.7.0. Since D12 there is no default-instance bypass: every
/// typed host passes through this sheet.
///
/// **Why a sheet and not an inline confirmation:** the user has just
/// typed a host name and tapped Continue — they are mid-action. An
/// inline acknowledgement would compete with the inline error / success
/// affordances already on the editor. A sheet hard-stops the flow,
/// surfaces the host string they are about to trust, and demands a
/// single explicit tap before persistence — exactly the shape Apple's
/// HIG specifies for trust-handoff moments.
private struct TrustBoundarySheet: View {
    let url: URL
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: HLSpace.lg) {
            ScrollView {
                VStack(alignment: .leading, spacing: HLSpace.lg) {
                    HStack(spacing: HLSpace.md) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.hlIcon(HLIconSize.hero))
                            .foregroundStyle(HLColor.statusWarn)
                        Text("onboarding.trustboundary.title")
                            .font(.hlTitle2)
                            .foregroundStyle(HLText.primary)
                    }
                    .padding(.top, HLSpace.xl)

                    Text("onboarding.trustboundary.body")
                        .font(.hlBody)
                        .foregroundStyle(HLText.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    HLCard {
                        VStack(alignment: .leading, spacing: HLSpace.xs) {
                            Text("onboarding.trustboundary.hostLabel")
                                .font(.hlCaption)
                                .foregroundStyle(HLText.secondary)
                            Text(url.host ?? url.absoluteString)
                                .font(.hlHeadline.monospaced())
                                .foregroundStyle(HLText.primary)
                                .accessibilityIdentifier("onboarding.trustboundary.host")
                        }
                    }
                }
                .padding(.horizontal, HLSpace.xl)
            }

            VStack(spacing: HLSpace.sm) {
                HLButton(
                    String(localized: "onboarding.trustboundary.confirm"),
                    icon: "checkmark.shield.fill",
                    variant: .primary,
                    size: .large,
                    action: onConfirm
                )
                .accessibilityIdentifier("onboarding.trustboundary.confirm")

                HLLinkButton("onboarding.trustboundary.cancel", action: onCancel)
                    .accessibilityIdentifier("onboarding.trustboundary.cancel")
            }
            .padding(.horizontal, HLSpace.xl)
            .padding(.bottom, HLSpace.xl)
        }
        .background(HLColor.background)
        .interactiveDismissDisabled(true)
    }
}

/// Scoped `Identifiable` wrapper so a `URL` payload can drive
/// `.sheet(item:)` without conforming a stdlib type module-wide. A
/// file-scope `URL: @retroactive Identifiable` would be visible to the
/// whole module — risking an ambiguous-conformance compile break if the
/// SDK (or any other file) adds its own, and silently giving every
/// `.sheet(item:)`/`ForEach` over a `URL` an `absoluteString` identity
/// that is wrong for most callers. The identity stays pinned to this one
/// screen.
///
/// `id` is the absolute string (not a fresh `UUID`) so behaviour matches
/// the former retroactive conformance exactly: two probes of the same
/// host yield the same identity and never stack duplicate sheets.
struct IdentifiableURL: Identifiable {
    var id: String {
        url.absoluteString
    }

    let url: URL
}
