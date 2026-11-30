import Foundation

/// **The setup flow as the server resolved it, read for this device.** Pure:
/// the server says which screens a flow has, in which order and where it
/// stands; this only says which native screen stands for each id and where
/// the walk begins.
enum SetupFlowPlan {
    /// The native screens the app has for the server's screen ids.
    enum NativeScreen: String, Sendable, Hashable, CaseIterable {
        case who
        case areas
        case units
        /// "Someone I look after" and "both": one sentence and Continue. The
        /// profile itself is created later on the web.
        case profile
        case sources
        case reminders
        case ai
    }

    /// What the app does with one screen id.
    enum Mapping: Equatable, Sendable {
        /// A native screen asks it.
        case native(NativeScreen)
        /// A known question this device cannot ask (data sources on a device
        /// without Apple Health): passed on the ledger.
        case passed
        /// An id this build has no screen for: skipped, nothing is written.
        case skipped
    }

    static func mapping(for screenID: String, includesHealthKit: Bool) -> Mapping {
        guard let native = NativeScreen(rawValue: screenID) else { return .skipped }
        if native == .sources, !includesHealthKit { return .passed }
        return .native(native)
    }

    // MARK: - Entry

    /// Whether a signed-in account walks the server's flow after sign-in.
    ///
    /// The server says so with `firstRunOwed` (HealthLog#1643), and the app
    /// follows exactly that. Only a server that does not send the field
    /// leaves the app its own rule: a flow that started on 1.50 (`planned`)
    /// resumes wherever it stands, and an account without a pinned plan
    /// resumes only when the app's completion read says setup is still owed
    /// (`nil`: that read did not resolve, which is never a "no").
    static func walksServerFlow(
        person: SetupState.Person,
        firstRunOwed: Bool?,
        accountSetupComplete: Bool?
    ) -> Bool {
        guard person.status == .pending, person.currentStep != nil else { return false }
        if let firstRunOwed { return firstRunOwed }
        return person.planned || accountSetupComplete == false
    }

    /// The screen the walk begins on: the server's `currentStep`, or an
    /// earlier screen this device still owes (Apple Health and the
    /// notification permission are asked per device). `nil` when no native
    /// screen is left from there on.
    static func entryScreen(
        person: SetupState.Person,
        includesHealthKit: Bool,
        owesDeviceScreens: Bool
    ) -> NativeScreen? {
        let screens = person.screens.map(\.id)
        guard let current = person.currentStep, let currentIndex = screens.firstIndex(of: current) else {
            return nil
        }
        var start = currentIndex
        if owesDeviceScreens {
            let deviceScreen: NativeScreen = includesHealthKit ? .sources : .reminders
            if let owed = screens.firstIndex(of: deviceScreen.rawValue), owed < start { start = owed }
        }
        return firstNative(in: screens[start...], includesHealthKit: includesHealthKit)
    }

    /// The native screen after `screen` in the server's order, `nil` at the
    /// end. The order is read from the state the server answered after the
    /// last write, so a plan pinned by "who" already counts.
    static func nextScreen(
        after screen: NativeScreen,
        person: SetupState.Person,
        includesHealthKit: Bool
    ) -> NativeScreen? {
        let screens = person.screens.map(\.id)
        guard let index = screens.firstIndex(of: screen.rawValue) else { return nil }
        return firstNative(in: screens[(index + 1)...], includesHealthKit: includesHealthKit)
    }

    /// The native screen before `screen`, `nil` on the first one.
    static func previousScreen(
        before screen: NativeScreen,
        person: SetupState.Person,
        includesHealthKit: Bool
    ) -> NativeScreen? {
        let screens = person.screens.map(\.id)
        guard let index = screens.firstIndex(of: screen.rawValue) else { return nil }
        return firstNative(in: screens[..<index].reversed(), includesHealthKit: includesHealthKit)
    }

    /// The known questions between `screen` and the next native one that
    /// this device passes on the ledger.
    static func passedScreens(
        after screen: NativeScreen,
        person: SetupState.Person,
        includesHealthKit: Bool
    ) -> [String] {
        let screens = person.screens.map(\.id)
        guard let index = screens.firstIndex(of: screen.rawValue) else { return [] }
        var passed: [String] = []
        for id in screens[(index + 1)...] {
            switch mapping(for: id, includesHealthKit: includesHealthKit) {
            case .native: return passed
            case .passed: passed.append(id)
            case .skipped: continue
            }
        }
        return passed
    }

    private static func firstNative(
        in screens: some Sequence<String>,
        includesHealthKit: Bool
    ) -> NativeScreen? {
        for id in screens {
            if case let .native(screen) = mapping(for: id, includesHealthKit: includesHealthKit) { return screen }
        }
        return nil
    }

    // MARK: - Progress

    /// One segment of the progress display.
    struct SegmentProgress: Equatable, Sendable, Identifiable {
        let id: String
        /// `0…1`: how far the segment is filled.
        let fraction: Double
    }

    /// The progress display: one bar per server segment. A segment before
    /// the current one is full, the current one fills a part per screen (the
    /// screen on display counts), a later one is empty. A segment without
    /// screens is left out.
    static func progress(person: SetupState.Person, current: NativeScreen?) -> [SegmentProgress] {
        let segments = person.segments.filter { !$0.screens.isEmpty }
        let currentSegment = current.flatMap { screen in
            segments.firstIndex { $0.screens.contains { $0.id == screen.rawValue } }
        }
        return segments.enumerated().map { index, segment in
            guard let currentSegment, let current else {
                return SegmentProgress(id: segment.id, fraction: 1)
            }
            if index < currentSegment { return SegmentProgress(id: segment.id, fraction: 1) }
            if index > currentSegment { return SegmentProgress(id: segment.id, fraction: 0) }
            let position = segment.screens.firstIndex { $0.id == current.rawValue } ?? 0
            return SegmentProgress(id: segment.id, fraction: Double(position + 1) / Double(segment.screens.count))
        }
    }

    /// The 1-based position of the current segment and the segment count,
    /// for the spoken progress.
    static func position(person: SetupState.Person, current: NativeScreen) -> (position: Int, total: Int) {
        let segments = person.segments.filter { !$0.screens.isEmpty }
        let index = segments.firstIndex { $0.screens.contains { $0.id == current.rawValue } } ?? 0
        return (index + 1, segments.count)
    }
}
