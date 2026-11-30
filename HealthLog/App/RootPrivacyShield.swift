import SwiftUI
#if canImport(LocalAuthentication)
    import LocalAuthentication
#endif

enum RootPrivacyShieldReason: Equatable, Sendable {
    case inactive
    case biometricLocked
}

/// What the window root shows. Only the biometric lock decides it: the locked
/// session unmounts the whole tree behind the shield. An inactive or
/// backgrounded scene keeps its tree; the scene's cover window
/// (``PrivacyCoverPolicy``) hides it from the app switcher instead, so a
/// fold, a resize or a trip to the switcher loses no screen, sheet or input.
enum RootPrivacyShieldPolicy {
    enum Resolution: Equatable, Sendable {
        /// The shield is the only view at the window root; the content is
        /// unmounted.
        case protected(RootPrivacyShieldReason)
        /// The content is mounted.
        case unprotected
    }

    /// `RootView` branches on exactly this. While locked, an inactive scene
    /// (the Face ID sheet itself) shows the plain brand face.
    static func resolve(sceneIsActive: Bool, biometricLocked: Bool) -> Resolution {
        guard biometricLocked else { return .unprotected }
        return .protected(sceneIsActive ? .biometricLocked : .inactive)
    }
}

/// When the cover window of a scene hides the app.
///
/// The system snapshots a scene for the app switcher as it leaves the
/// foreground. On the phone (the Duo included) the switcher and the Control
/// Centre show it inactive first, so the cover comes at `.inactive`. An iPad
/// scene is also inactive while it merely lost focus to another window in
/// Stage Manager and stays fully visible; a cover there would lie
/// permanently over a window the user is looking at. So the iPad covers at
/// `.background`, and at `.inactive` when no other scene of the app is active
/// and the scene is not a window that stays on screen beside others: a scene
/// filling the screen that goes inactive is on its way into the app switcher
/// (``PrivacyCoverController/staysOnScreen(phase:sceneSize:screenSize:)``).
enum PrivacyCoverPolicy {
    enum Idiom: Equatable, Sendable {
        case phone
        case pad
    }

    enum Phase: Equatable, Sendable {
        case active
        case inactive
        case background
    }

    /// - Parameters:
    ///   - idiom: the scene's device idiom; injected, so the rule is testable.
    ///   - phase: the scene's phase.
    ///   - anotherSceneActive: some other scene of the app is foreground active.
    ///   - visibleInForeground: the scene is still on screen.
    static func covers(
        idiom: Idiom,
        phase: Phase,
        anotherSceneActive: Bool,
        visibleInForeground: Bool
    ) -> Bool {
        switch (idiom, phase) {
        case (_, .active): false
        case (_, .background): true
        case (.phone, .inactive): true
        case (.pad, .inactive): !anotherSceneActive && !visibleInForeground
        }
    }
}

/// The window root's one branch: the shield while the biometric lock holds,
/// the content otherwise. The content keeps its identity, and so its state,
/// through every scene phase; only the lock unmounts it.
struct RootPrivacyComposition<Shield: View, Content: View>: View {
    let resolution: RootPrivacyShieldPolicy.Resolution
    @ViewBuilder let shield: (RootPrivacyShieldReason) -> Shield
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch resolution {
        case let .protected(reason):
            shield(reason)
        case .unprotected:
            content()
        }
    }
}

/// The only view mounted at the window root while a privacy boundary is active.
/// Its first paint is an opaque, non-PHI substrate; no authenticated environment
/// value or presentation state is read while the protected branch is mounted.
///
/// Both faces put the heart in the exact middle of the screen and nothing else
/// in its band, so going from the switcher cover to the lock moves nothing.
/// The cover is the heart alone. The lock adds two quiet things at the edges:
/// the line at the foot that says how to unlock, and the sign-out symbol at the
/// top trailing corner. The whole surface is the unlock button.
struct RootPrivacyShield: View {
    let reason: RootPrivacyShieldReason
    let onUnlock: () -> Void
    let onSignOut: () -> Void
    private let checksDevice: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var unavailabilityHint: String?

    init(reason: RootPrivacyShieldReason, onUnlock: @escaping () -> Void, onSignOut: @escaping () -> Void) {
        self.reason = reason
        self.onUnlock = onUnlock
        self.onSignOut = onSignOut
        checksDevice = true
    }

    /// A fixed answer instead of the device check, so tests draw both faces
    /// of the lock whatever the test device offers.
    init(
        reason: RootPrivacyShieldReason,
        unavailabilityHint: String?,
        onUnlock: @escaping () -> Void,
        onSignOut: @escaping () -> Void
    ) {
        self.reason = reason
        self.onUnlock = onUnlock
        self.onSignOut = onSignOut
        checksDevice = false
        _unavailabilityHint = State(initialValue: unavailabilityHint)
    }

    /// The SF Symbol of the sign-out action at the top trailing corner.
    static let signOutSymbol = "rectangle.portrait.and.arrow.right"
    static let lockedIdentifier = "rootPrivacyShield.locked"

    var body: some View {
        ZStack {
            // The face fills the whole screen, so the heart stands in its
            // exact middle; the lock's edges keep to the safe area.
            ZStack {
                opaqueSubstrate
                HLColor.background
                HeartMarkView()
            }
            .ignoresSafeArea()
            if reason == .biometricLocked {
                lockChrome
            }
        }
        .accessibilityElement(children: reason == .inactive ? .ignore : .contain)
        .accessibilityIdentifier(reason == .inactive ? PrivacyCoverView.accessibilityIdentifier : Self.lockedIdentifier)
        .accessibilityLabel(Text(verbatim: "HealthLog"))
        .task(id: reason) {
            guard reason == .biometricLocked, checksDevice else { return }
            await refreshUnavailabilityHint()
        }
    }

    private var opaqueSubstrate: Color {
        colorScheme == .dark ? .black : .white
    }

    /// What the foot of the lock says: how to unlock, or, on a device without
    /// Face ID, Touch ID and passcode, why it cannot.
    static func footerText(unavailabilityHint: String?) -> LocalizedStringKey {
        if let unavailabilityHint, !unavailabilityHint.isEmpty {
            return LocalizedStringKey(unavailabilityHint)
        }
        return "privacyShield.tapToUnlock"
    }

    /// What a tap on the surface does: unlock, or nothing when the device
    /// offers no way to.
    static func unlockAction(unavailabilityHint: String?, onUnlock: @escaping () -> Void) -> (() -> Void)? {
        if let unavailabilityHint, !unavailabilityHint.isEmpty {
            return nil
        }
        return onUnlock
    }

    /// The edges keep to the safe area; the heart's place is known from the
    /// insets, since the face around it fills the whole screen.
    private var lockChrome: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            // The heart's lower edge in this frame. The foot keeps to the room
            // under it, so a long hint at large text scrolls instead of
            // running into the heart.
            let middle = (proxy.size.height + insets.top + insets.bottom) / 2 - insets.top
            let room = max(0, proxy.size.height - middle - HLIconSize.cover / 2 - HLSpace.xl - HLSpace.lg)
            let action = Self.unlockAction(unavailabilityHint: unavailabilityHint, onUnlock: onUnlock)
            ZStack {
                unlockSurface(action: action)
                    .ignoresSafeArea()
                VStack(spacing: 0) {
                    HStack {
                        Spacer(minLength: 0)
                        signOutButton
                    }
                    Spacer(minLength: 0)
                    footer(room: room)
                        .allowsHitTesting(action == nil)
                }
            }
        }
    }

    private func unlockSurface(action: (() -> Void)?) -> some View {
        Button(action: { action?() }, label: {
            Color.clear.contentShape(Rectangle())
        })
        .buttonStyle(ShieldSurfaceButtonStyle())
        .disabled(action == nil)
        .accessibilityLabel(Text("privacyShield.unlock"))
        .accessibilityHint(Text(Self.footerText(unavailabilityHint: unavailabilityHint)))
        .accessibilityIdentifier(LockOverlay.unlockButtonIdentifier)
    }

    private var signOutButton: some View {
        Button(action: onSignOut) {
            Label("Sign out", systemImage: Self.signOutSymbol)
                .labelStyle(.iconOnly)
                .hlText(.prose, status: HLText.secondary)
                .frame(minWidth: HLHitTarget.minimum, minHeight: HLHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, HLSpace.sm)
        .accessibilityIdentifier(LockOverlay.signOutButtonIdentifier)
    }

    private func footer(room: CGFloat) -> some View {
        let text = Text(Self.footerText(unavailabilityHint: unavailabilityHint))
            .hlText(.note)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, HLSpace.xxl)
        return ViewThatFits(in: .vertical) {
            text
            ScrollView { text }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: room, alignment: .bottom)
        .padding(.bottom, HLSpace.xl)
        // The surface button carries this text as its hint.
        .accessibilityHidden(true)
    }

    @MainActor
    private func refreshUnavailabilityHint() async {
        #if canImport(LocalAuthentication)
            let context = LAContext()
            var error: NSError?
            if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
                unavailabilityHint = "Face ID, Touch ID or device passcode are unavailable on this device. Please enable them in the iPhone Settings or sign out here."
            } else {
                unavailabilityHint = nil
            }
        #else
            unavailabilityHint = nil
        #endif
    }
}

/// The lock surface is a button without a look: no highlight, no dimming, so
/// the heart above it never changes as it is pressed.
private struct ShieldSurfaceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// The app's heart with its pulse line, one ink on the background, at the
/// size of a cover glyph. A vector template (`HeartMark`), so it is sharp at
/// every size and takes its colour from the foreground style.
struct HeartMarkView: View {
    static let assetName = "HeartMark"

    var body: some View {
        Image(Self.assetName)
            .resizable()
            .scaledToFit()
            .frame(height: HLIconSize.cover)
            .foregroundStyle(HLText.primary)
            .accessibilityHidden(true)
    }
}

#if DEBUG
    extension RootPrivacyShield {
        /// `-uitest-privacy-shield locked|cover` shows the shield alone, for
        /// pictures of the lock screen and the switcher cover.
        static let shotArgument = "-uitest-privacy-shield"

        static func shotReason(arguments: [String]) -> RootPrivacyShieldReason? {
            guard let index = arguments.firstIndex(of: shotArgument), index + 1 < arguments.count else { return nil }
            switch arguments[index + 1] {
            case "locked": return .biometricLocked
            case "cover": return .inactive
            default: return nil
            }
        }
    }
#endif
