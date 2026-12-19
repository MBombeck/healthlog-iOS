import Foundation

// MARK: - AI refusal + module mirror wiring

extension AppContainer {
    /// Wires `APIClient` → ``AICapabilityGate`` so an AI
    /// refusal (``HLError/aiUnavailable(_:)``) flips the named capabilities off
    /// on the same tick the route refuses, and hands the gate to ``ModuleGate``
    /// so every `/api/auth/me` load (which ModuleGate already performs) also
    /// applies the `ai` block. No extra request.
    ///
    /// Detached because APIClient is an actor and the gate is `@MainActor`;
    /// idempotent on the APIClient side (`setAIRefusalHandler` overwrites).
    static func wireAIRefusalMirror(
        apiClient: APIClient,
        gate: AICapabilityGate,
        moduleGate: ModuleGate
    ) {
        moduleGate.aiCapabilityGate = gate
        // The `features` block rides the same load and is
        // kept next to the server version every capability gate reads.
        moduleGate.serverFeaturesSink = { features in
            KnownServerVersion.recordFeatures(ServerFeatures.recorded(features))
        }
        // Explicit capture: the handler holds the gate weakly; Swift 6.4
        // (#ImplicitStrongCapture) wants the outer strong capture named.
        Task.detached { [gate] in
            await apiClient.setAIRefusalHandler { @Sendable [weak gate] refusal in
                await MainActor.run {
                    gate?.applyRefusal(refusal)
                }
            }
        }
    }

    /// Wires `APIClient` → `ModuleGate` so a `403 + meta.errorCode:
    /// "module.disabled"` flips the matching module OFF in the gate on the same
    /// tick the route 403's. Without this hop the gate would only update on the
    /// next `/api/auth/me` refresh — the surface would race the user's tap.
    ///
    /// The gate mirror is a **convenience**: the typed
    /// `HLError.moduleDisabled(_:)` returned by APIClient stays the
    /// authoritative signal. Detached + fire-and-forget at init time;
    /// idempotent on the APIClient side (`setModuleDisabledHandler` overwrites).
    static func wireModuleDisabledMirror(
        apiClient: APIClient,
        gate: ModuleGate
    ) {
        // #240: every change of the map reaches the request gate in the
        // same main-actor tick, so a module switched on is asked for by the
        // very next request and one switched off by none.
        // Until the first `/api/auth/me` answers, the gate starts from the map
        // of the last session, so a cold start is gated from its first request.
        let routes = apiClient.moduleRoutes
        routes.update(modules: gate.modules ?? launchModuleMap())
        gate.observeModules { _, new in routes.update(modules: new) }
        Task.detached {
            await apiClient.setModuleDisabledHandler { @Sendable module in
                await MainActor.run {
                    gate.applyDisabled(wireKey: module)
                }
            }
        }
    }

    /// The module map the request gate starts from
    /// (``ModuleStateMirror/launchModules(environment:mirror:)``). `nil` (all
    /// on) in a hermetic UI test, whose fixtures answer `/api/auth/me`.
    static func launchModuleMap() -> [String: Bool]? {
        #if DEBUG
            if HermeticUITestSupport.isActive { return nil }
        #endif
        return ModuleStateMirror.launchModules()
    }

    /// Constructs the on-device assistant service singletons, each reading the
    /// live ``AICapabilityGate`` shadow on every call, so a capability the
    /// server switches off mid-session stops the next inference (#115 · 0.2:
    /// `onDeviceAllowed`). Daily briefing and the smart reminder phrase follow
    /// `briefing`; per-metric trend observations follow `statusText`.
    static func makeAssistantServices(aiCapabilities: any AICapabilityReading) -> AssistantServiceBundle {
        AssistantServiceBundle(
            briefing: OnDeviceBriefingService(aiCapabilities: aiCapabilities),
            trend: TrendObservationsService(aiCapabilities: aiCapabilities),
            smartReminder: SmartReminderPhraseService(aiCapabilities: aiCapabilities)
        )
    }

    /// Value-type bundle for the three on-device assistant services. Lives
    /// at file-scope (vs nested in `AppContainer`) so the factory return
    /// type stays nameable from the call site without `AppContainer.…`
    /// prefix churn.
    struct AssistantServiceBundle {
        let briefing: OnDeviceBriefingService
        let trend: TrendObservationsService
        let smartReminder: SmartReminderPhraseService
    }
}
