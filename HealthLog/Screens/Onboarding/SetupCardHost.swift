import SwiftUI

/// **The setup card with its ways out**, for the start page: draws nothing
/// unless the server lists `setup.resolved-state` and says the card shows.
/// Each open row goes the way the app already has for it; "Continue setting
/// up" opens the setup flow at the server's current step.
///
/// The reads hang on ``SetupCardReads``, on the page, because the card draws
/// nothing for most accounts.
struct SetupCardHost: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.appContainer) private var container
    @Environment(\.deviceProfile) private var deviceProfile
    @Environment(\.openURL) private var openURL
    @State private var flow: SetupFlowModel?

    private var includesHealthKit: Bool {
        HealthKitAvailabilityPolicy(idiom: deviceProfile.idiom).onboardingIncludesHealthKitStep
    }

    var body: some View {
        if let store = container?.setupStore, let person = store.card {
            SetupCard(
                rows: SetupTaskPresentation.rows(
                    for: person.tasks,
                    resumesNatively: Self.resumesNatively(person: person, includesHealthKit: includesHealthKit)
                ),
                isHiding: store.isDismissing,
                hideFailure: store.dismissFailure,
                onOpen: { open($0, store: store) },
                onHide: { Task { await store.setCardDismissed(true) } }
            )
            .fullScreenCover(item: $flow) { model in
                SetupFlowView(
                    model: model,
                    onFinished: { close(store: store) },
                    onClose: { close(store: store) }
                )
            }
        }
    }

    /// Whether "Continue setting up" has a native screen to open.
    static func resumesNatively(person: SetupState.Person, includesHealthKit: Bool) -> Bool {
        SetupFlowPlan.entryScreen(person: person, includesHealthKit: includesHealthKit, owesDeviceScreens: false) != nil
    }

    private func open(_ row: SetupTaskPresentation, store: SetupStore) {
        store.noteTaskOpened()
        SetupTaskPerformer(
            router: router,
            onResumeFlow: { resume(store: store) },
            openWeb: { path in
                guard let base = container?.environment.baseURL,
                      let url = URL(string: path, relativeTo: base)?.absoluteURL else { return }
                openURL(url)
            }
        )
        .perform(row.route)
    }

    private func resume(store: SetupStore) {
        guard let container, let state = store.state else { return }
        let model = SetupFlowModel(transport: SetupRepository(api: container.api), includesHealthKit: includesHealthKit)
        Task {
            if await model.begin(state: state, owesDeviceScreens: false) { flow = model }
        }
    }

    private func close(store: SetupStore) {
        flow = nil
        Task { await store.refresh() }
    }
}

extension SetupFlowModel: Identifiable {}

/// Keeps the setup state behind the card current: once when the page
/// appears and again on return from where a row led. Self-gated: without the
/// feature key nothing is asked.
struct SetupCardReads: ViewModifier {
    @Environment(\.appContainer) private var container

    func body(content: Content) -> some View {
        content
            .task { await container?.setupStore.refresh() }
            .onAppear {
                guard let store = container?.setupStore else { return }
                Task { await store.refreshIfTaskWasOpened() }
            }
    }
}
