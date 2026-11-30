// App-target symbols (router, shell, stores); skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    // swiftlint:disable force_unwrapping file_length

    /// **A switched-off module leaves every surface, not only the screens.**
    ///
    /// The Meds tab and its sidebar row, the links that point at medications or
    /// mood, the local reminders and Live Activities, the App Group mirror the
    /// widgets, controls and App Intents read, and the module-bound cards on
    /// Home. Each surface is checked with the module on and off, and the router
    /// is checked across a change of the map while the app runs.
    @MainActor
    @Suite("Module off: the Meds tab, links and the router")
    struct ModuleOffRouterTests {
        private static let offLayout = ShellLayout(sizeClass: .compact, enabledSections: [], medicationsTab: false)
        private static let onLayout = ShellLayout(sizeClass: .compact, enabledSections: [], medicationsTab: true)

        private static func router(medicationsOn: Bool = true, moodOn: Bool = true) -> AppRouter {
            let router = AppRouter()
            router.isModuleEnabled = { key in
                switch key {
                case .medications: medicationsOn
                case .mood: moodOn
                default: true
                }
            }
            return router
        }

        @Test("resolve never selects the Meds tab while it is not built", arguments: [UserInterfaceSizeClass.compact, .regular])
        func resolveKeepsSelectionOffMeds(sizeClass: UserInterfaceSizeClass) {
            let off = AppRouter.resolve(.meds, sizeClass: sizeClass, enabledSections: [], medicationsTab: false)
            #expect(off == .select(.home))
            let on = AppRouter.resolve(.meds, sizeClass: sizeClass, enabledSections: [], medicationsTab: true)
            #expect(on == .select(.meds))
            // The default keeps every existing call site where it was.
            #expect(AppRouter.resolve(.meds, sizeClass: sizeClass, enabledSections: []) == .select(.meds))
        }

        @Test("the pass between a map change and the layout report shows Home, not the missing tab")
        func displayedTabCoversTheGap() {
            let router = Self.router()
            router.selectedTab = .meds
            #expect(router.displayedTab(in: Self.offLayout) == .home)
            #expect(router.displayedTab(in: Self.onLayout) == .meds)
        }

        @Test("switched off at runtime: the selection leaves Meds before the tab goes, with the notice")
        func runtimeSwitchOffMovesSelection() {
            let router = Self.router()
            router.applyShellLayout(Self.onLayout)
            router.selectedTab = .meds
            router.medsPath.append(MedicationDetailRoute(id: "m1"))

            router.applyShellLayout(Self.offLayout)

            #expect(router.selectedTab == .home)
            #expect(router.medsPath.isEmpty)
            #expect(router.moduleOffNotice?.module == .medications)
        }

        @Test("switched off while on another tab: the selection stays, no notice")
        func runtimeSwitchOffElsewhereKeepsSelection() {
            let router = Self.router()
            router.applyShellLayout(Self.onLayout)
            router.selectedTab = .more
            router.applyShellLayout(Self.offLayout)
            #expect(router.selectedTab == .more)
            #expect(router.moduleOffNotice == nil)
        }

        @Test("off, on, off again in a row: every pass ends on a built tab")
        func runtimeFlipFlop() {
            let router = Self.router()
            for _ in 0 ..< 3 {
                router.applyShellLayout(Self.onLayout)
                router.selectResolved(.meds)
                #expect(router.selectedTab == .meds)
                router.applyShellLayout(Self.offLayout)
                #expect(router.selectedTab == .home)
                router.selectResolved(.meds)
                #expect(router.selectedTab == .home)
                #expect(AuthenticatedShell.tabContract(for: Self.offLayout).allSatisfy { !$0.contains("meds") })
            }
        }

        @Test("a reminder link with the module off lands on Home with the notice and parks no landing")
        func reminderLinkWhenOff() {
            let router = Self.router(medicationsOn: false)
            router.apply(.medicationDue(id: "m1", slot: .now), isAuthenticated: true)
            #expect(router.selectedTab == .home)
            #expect(router.pendingMedicationLanding == nil)
            #expect(router.moduleOffNotice?.module == .medications)

            router.apply(.medication(id: "m1"), isAuthenticated: true)
            #expect(router.selectedTab == .home)
            #expect(router.medsPath.isEmpty)
            router.apply(.medicationHistory(id: "m1"), isAuthenticated: true)
            router.apply(.medications, isAuthenticated: true)
            #expect(router.selectedTab == .home)
            #expect(router.medsPath.isEmpty)
        }

        @Test("the same reminder link with the module on opens the Meds list as before")
        func reminderLinkWhenOn() {
            let router = Self.router(medicationsOn: true)
            router.apply(.medicationDue(id: "m1", slot: nil), isAuthenticated: true)
            #expect(router.selectedTab == .meds)
            #expect(router.pendingMedicationLanding?.medicationId == "m1")
            #expect(router.moduleOffNotice == nil)
            router.apply(.medication(id: "m1"), isAuthenticated: true)
            #expect(router.medsPath.count == 1)
        }

        @Test("a link parked before sign-in follows the module at the moment it is applied")
        func coldStartLinkWhenOff() {
            let router = Self.router(medicationsOn: false)
            router.apply(.medicationDue(id: "m1", slot: nil), isAuthenticated: false)
            router.consumePendingRoute()
            #expect(router.selectedTab == .home)
            #expect(router.moduleOffNotice?.module == .medications)
        }

        @Test("the layout alone closes the Meds tab even before the gate is wired")
        func layoutClosesMedsWithoutGate() {
            let router = AppRouter()
            router.applyShellLayout(Self.offLayout)
            router.apply(.medications, isAuthenticated: true)
            #expect(router.selectedTab == .home)
            #expect(router.moduleOffNotice?.module == .medications)
        }

        @Test("quick intake and the mood sheet are not offered for a switched-off module")
        func quickEntriesWhenOff() {
            let router = Self.router(medicationsOn: false, moodOn: false)
            router.requestMedicationQuickIntake()
            #expect(router.medicationQuickIntakeRequestCount == 0)
            #expect(router.moduleOffNotice?.module == .medications)
            router.apply(.mood, isAuthenticated: true)
            #expect(router.moodQuickEntryRequestCount == 0)
            #expect(router.moduleOffNotice?.module == .mood)
            #expect(router.selectedTab == .home)
        }

        @Test("with the modules on, quick intake and the mood sheet open as before")
        func quickEntriesWhenOn() {
            let router = Self.router()
            router.requestMedicationQuickIntake()
            router.apply(.mood, isAuthenticated: true)
            #expect(router.medicationQuickIntakeRequestCount == 1)
            #expect(router.moodQuickEntryRequestCount == 1)
            #expect(router.moduleOffNotice == nil)
        }

        @Test("two links are two notices; only the shown one is dismissed")
        func noticeSequence() throws {
            let router = Self.router(medicationsOn: false)
            router.apply(.medications, isAuthenticated: true)
            let first = try #require(router.moduleOffNotice)
            router.apply(.medications, isAuthenticated: true)
            let second = try #require(router.moduleOffNotice)
            #expect(second.sequence == first.sequence + 1)
            router.dismissModuleOffNotice(first)
            #expect(router.moduleOffNotice == second)
            router.dismissModuleOffNotice(second)
            #expect(router.moduleOffNotice == nil)
        }

        @Test("the notice's action opens Settings, Modules on the More stack")
        func openModuleSettings() {
            let router = Self.router(medicationsOn: false)
            router.apply(.medications, isAuthenticated: true)
            router.openModuleSettings()
            #expect(router.selectedTab == .more)
            #expect(router.morePath.count == 2)
            #expect(router.moduleOffNotice == nil)
        }

        @Test("the action is offered only for the person's own switch")
        func noticeActionFollowsTheReason() {
            // Read into values first: `#expect` expands a direct call of this
            // nonisolated static into an unused-result error.
            let ownOrUnknown = [nil, ModuleAccessState.disabled].map { ModuleOffNotice.offersModuleSettings(state: $0) }
            let somebodyElses = [ModuleAccessState.unavailable, .notGranted].map { ModuleOffNotice.offersModuleSettings(state: $0) }
            #expect(ownOrUnknown == [true, true])
            #expect(somebodyElses == [false, false])
            #expect(ModuleOffNotice.detail(reason: "R") == "R")
            #expect(ModuleOffNotice(module: .medications, sequence: 1).titleKey == "module.off.notice.medications.title")
            #expect(ModuleOffNotice(module: .labs, sequence: 1).titleKey == "module.off.notice.generic.title")
        }
    }

    @MainActor
    @Suite("Module off: the tab bar, the sidebar and the keyboard")
    struct ModuleOffShellContractTests {
        @Test("compact: the bar has no Meds tab while the module is off, and has it while it is on")
        func compactBar() {
            let off = AuthenticatedShell.tabContract(for: ShellLayout(sizeClass: .compact, enabledSections: [], medicationsTab: false))
            #expect(off.count == 4)
            #expect(!off.contains { $0.hasPrefix("tab meds") })
            let on = AuthenticatedShell.tabContract(for: ShellLayout(sizeClass: .compact, enabledSections: []))
            #expect(on.contains { $0.hasPrefix("tab meds") })
        }

        @Test("regular: the sidebar has no Medications row while the module is off")
        func regularSidebar() {
            let off = ShellLayout(sizeClass: .regular, enabledSections: [], medicationsTab: false)
            #expect(AuthenticatedShell.sidebarMainRows(for: off).map(\.id) == [.home, .insights])
            #expect(!AuthenticatedShell.tabContract(for: off).contains { $0.hasPrefix("row meds") })
            let on = ShellLayout(sizeClass: .regular, enabledSections: [])
            #expect(AuthenticatedShell.sidebarMainRows(for: on).map(\.id) == [.home, .meds, .insights])
        }

        @Test("the detail lets a mounted Meds page go when the module goes off")
        func detailDropsMeds() {
            let off = ShellLayout(sizeClass: .regular, enabledSections: [], medicationsTab: false)
            #expect(ShellDetailMemory.mounted(visited: [.home, .meds], selected: .home, layout: off) == [.home])
            let on = ShellLayout(sizeClass: .regular, enabledSections: [])
            #expect(ShellDetailMemory.mounted(visited: [.home, .meds], selected: .home, layout: on) == [.home, .meds])
        }

        @Test("Cmd-2 and the Go menu offer no Meds while the module is off")
        func keyboardSlots() {
            let off = ShellLayout(sizeClass: .regular, enabledSections: [], medicationsTab: false)
            #expect(!ShellKeyCommands.tabSlots(in: off).contains { $0.tab.id == .meds })
            #expect(ShellKeyCommands.tabSlots(in: .initial).contains { $0.tab.id == .meds })
        }
    }

    @Suite("Module off: the App Group mirror for widgets, controls and App Intents")
    struct ModuleStateMirrorTests {
        private static func defaults() -> UserDefaults {
            let suite = "test.moduleMirror.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            return defaults
        }

        @Test("an install from before the mirror reads every module on")
        func noRecordFailsOpen() {
            let mirror = ModuleStateMirror(defaults: Self.defaults())
            #expect(mirror.read() == nil)
            for key in ModuleKey.allCases {
                #expect(mirror.isEnabled(key))
            }
        }

        @Test("the written map is read back, versioned, absent keys on")
        func roundTrip() throws {
            let mirror = ModuleStateMirror(defaults: Self.defaults())
            let at = Date(timeIntervalSince1970: 1_800_000_000)
            mirror.write(modules: ["medications": false, "mood": true], now: at)
            let record = try #require(mirror.read())
            #expect(record.version == ModuleStateMirror.Record.currentVersion)
            #expect(record.modules == ["medications": false, "mood": true])
            #expect(record.writtenAt == at)
            #expect(mirror.isOff(.medications))
            #expect(mirror.isEnabled(.mood))
            #expect(mirror.isEnabled(.glucose))
        }

        @Test("a map without modules and a cleared record read on again")
        func nilMapAndClear() {
            let mirror = ModuleStateMirror(defaults: Self.defaults())
            mirror.write(modules: ["medications": false])
            mirror.write(modules: nil)
            #expect(mirror.isEnabled(.medications))
            mirror.write(modules: ["medications": false])
            mirror.clear()
            #expect(mirror.isEnabled(.medications))
        }

        @Test("a record of an unknown version or unreadable bytes fails open")
        func unknownVersionFailsOpen() {
            let defaults = Self.defaults()
            let future = #"{"version":2,"modules":{"medications":false},"writtenAt":"2026-11-28T10:00:00Z"}"#
            defaults.set(Data(future.utf8), forKey: ModuleStateMirror.defaultsKey)
            let mirror = ModuleStateMirror(defaults: defaults)
            #expect(mirror.read() == nil)
            #expect(mirror.isEnabled(.medications))
            defaults.set(Data("not json".utf8), forKey: ModuleStateMirror.defaultsKey)
            #expect(mirror.isEnabled(.medications))
        }

        @Test("widgets: next dose and compliance follow medications, mood follows mood, the others no module")
        func widgetMapping() {
            let mirror = ModuleStateMirror(defaults: Self.defaults())
            #expect(WidgetModuleGate.module(forWidgetKind: WidgetKind.nextDose) == .medications)
            #expect(WidgetModuleGate.module(forWidgetKind: WidgetKind.compliance) == .medications)
            #expect(WidgetModuleGate.module(forWidgetKind: WidgetKind.mood) == .mood)
            #expect(WidgetModuleGate.module(forWidgetKind: WidgetKind.healthScore) == nil)
            #expect(!WidgetModuleGate.isOff(widgetKind: WidgetKind.nextDose, mirror: mirror))
            mirror.write(modules: ["medications": false])
            #expect(WidgetModuleGate.isOff(widgetKind: WidgetKind.nextDose, mirror: mirror))
            #expect(WidgetModuleGate.isOff(widgetKind: WidgetKind.compliance, mirror: mirror))
            #expect(!WidgetModuleGate.isOff(widgetKind: WidgetKind.mood, mirror: mirror))
            #expect(!WidgetModuleGate.isOff(widgetKind: WidgetKind.healthScore, mirror: mirror))
            #expect(WidgetModuleGate.titleKey(.medications) == "widget.module_off.medications")
            #expect(WidgetModuleGate.titleKey(.mood) == "widget.module_off.mood")
        }

        @Test("an intent of a switched-off module answers with its own sentence")
        func intentRefusalCopy() {
            #expect(IntentCopy.moduleOffResource(.medications).key == "intents.moduleOff.medications")
            #expect(IntentCopy.moduleOffResource(.mood).key == "intents.moduleOff.mood")
            #expect(IntentCopy.moduleOffResource(.glucose).key == "intents.moduleOff.glucose")
            #expect(IntentCopy.moduleOffResource(.labs).key == "intents.moduleOff.generic")
        }
    }

    @MainActor
    @Suite("Module off: the gate tells its observers")
    struct ModuleGateObserverTests {
        @Test("every real change reaches the observer with the map before and after, an unchanged one does not")
        func observerSeesChanges() {
            let gate = ModuleGate()
            var seen: [([String: Bool]?, [String: Bool]?)] = []
            gate.observeModules { old, new in seen.append((old, new)) }

            gate.apply(modules: ["medications": false])
            gate.apply(modules: ["medications": false])
            gate.applyDisabled(wireKey: "mood")
            gate.clearOnLogout()

            #expect(seen.count == 3)
            #expect(seen[0].0 == nil)
            #expect(seen[0].1 == ["medications": false])
            #expect(seen[1].1 == ["medications": false, "mood": false])
            #expect(seen[2].1 == nil)
        }

        @Test("the reminders are re-planned only when medications flips")
        func medicationsFlip() {
            #expect(ModuleSurfaceChange.medicationsFlipped(from: nil, to: ["medications": false]))
            #expect(ModuleSurfaceChange.medicationsFlipped(from: ["medications": false], to: ["medications": true]))
            #expect(ModuleSurfaceChange.medicationsFlipped(from: ["medications": false], to: nil))
            #expect(!ModuleSurfaceChange.medicationsFlipped(from: ["mood": true], to: ["mood": false]))
            #expect(!ModuleSurfaceChange.medicationsFlipped(from: nil, to: ["medications": true]))
        }
    }

    @MainActor
    @Suite("Module off: no medication reminder, no Live Activity, and back again")
    struct ModuleOffReminderPlanningTests {
        @Test("the planning gate is closed while the module is off and opens again with it")
        func planningGate() {
            let gate = ModuleGate()
            let planning = AppContainer.medicationPlanningGate(device: { true }, moduleGate: gate)
            #expect(planning())
            gate.apply(modules: ["medications": false])
            #expect(!planning())
            gate.apply(modules: ["medications": true])
            #expect(planning())
            // A device that does not plan stays closed whatever the module says.
            #expect(!AppContainer.medicationPlanningGate(device: { false }, moduleGate: gate)())
            // No gate wired: the device decides.
            #expect(AppContainer.medicationPlanningGate(device: { true }, moduleGate: nil)())
        }

        @Test("module off: the planners reconcile against nothing, so armed reminders go; on: they come back")
        func remindersClearedAndReplanned() throws {
            let outbox = try OutboxQueue(inMemory: true)
            let store = MedicationsStore(repo: MedicationsRepository(api: ModuleOffNoAPI(), outbox: outbox), swr: nil)
            let medication = try MedicationRemindersActiveTests.reminding()
            store._testForceSet(medications: [medication])
            let gate = ModuleGate()
            store.localPlanningGate = AppContainer.medicationPlanningGate(device: { true }, moduleGate: gate)
            #expect(store.plannedMedications.map(\.id) == [medication.id])

            gate.apply(modules: ["medications": false])
            #expect(store.plannedMedications.isEmpty)

            #if canImport(SpeziScheduler) && canImport(UserNotifications)
                let now = Date.now
                let armed = MedicationsSchedulerModule.desiredTaskIDs(for: [medication], now: now)
                #expect(!armed.isEmpty)
                // Off: nothing is desired, so every armed task is an orphan the pass deletes.
                let desiredOff = MedicationsSchedulerModule.desiredTaskIDs(for: store.plannedMedications, now: now)
                #expect(desiredOff.isEmpty)
                #expect(MedicationsSchedulerModule.orphanTaskIDs(existing: armed, desired: desiredOff) == armed)
                // On again: the same tasks are desired and nothing is deleted.
                gate.apply(modules: ["medications": true])
                let desiredOn = MedicationsSchedulerModule.desiredTaskIDs(for: store.plannedMedications, now: now)
                #expect(desiredOn == armed)
                #expect(MedicationsSchedulerModule.orphanTaskIDs(existing: armed, desired: desiredOn).isEmpty)
            #endif
        }

        @Test("module off: no Live Activity and no alarm is armed for any medication")
        func liveActivityPredicate() throws {
            let suite = "test.moduleOff.delivery.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defaults.removePersistentDomain(forName: suite)
            let prefs = DeliveryPreferencesStore(defaults: defaults)
            prefs.setLocalOverride(true, medicationId: "m1", channel: .liveActivity)
            let gate = ModuleGate()
            prefs.localPlanningGate = AppContainer.medicationPlanningGate(device: { true }, moduleGate: gate)
            #expect(prefs.enabledPredicate(for: .liveActivity)("m1"))
            gate.apply(modules: ["medications": false])
            #expect(!prefs.enabledPredicate(for: .liveActivity)("m1"))
            #expect(!prefs.enabledPredicate(for: .criticalAlarm)("m1"))
            gate.apply(modules: ["medications": true])
            #expect(prefs.enabledPredicate(for: .liveActivity)("m1"))
        }
    }

    @MainActor
    @Suite("Module off: Home follows the modules, with and without Home D")
    struct ModuleOffHomeTests {
        @Test("the compliance card stands only while the medications module is on", arguments: [false, true])
        func complianceCard(homeD: Bool) {
            let on = ComplianceRingCard.isShown(tileVisible: true, medicationsOn: true, homeD: homeD, heroNamesMedications: false)
            let off = ComplianceRingCard.isShown(tileVisible: true, medicationsOn: false, homeD: homeD, heroNamesMedications: false)
            // Home D has no compliance card at all; without it the module decides.
            #expect(on == !homeD)
            #expect(!off)
        }

        @Test("the mood tile and the other module tiles leave Home with their module")
        func moduleTiles() {
            let gate = ModuleGate(modules: ["mood": false, "recovery": false])
            let disabled = gate.dashboardDisabledMetricKinds()
            #expect(disabled.contains(.mood))
            #expect(disabled.contains(.cardioRecovery))
            #expect(!disabled.contains(.pulse))
            #expect(ModuleGate(modules: ["mood": true]).dashboardDisabledMetricKinds().isEmpty)
        }

        @Test("Home D: the sleep ring follows sleep, readiness follows recovery, the health score stands")
        func scoreRing() throws {
            let digest = try HomeDFixtures.digest(asks: nil)
            let morning = try HomeDFixtures.morning()
            let all = TodayScoreRowPresentation.tiles(digest: digest, morning: morning, isModuleEnabled: { _ in true })
            #expect(all.map(\.id) == [.health, .sleep, .readiness])
            let sleepOff = TodayScoreRowPresentation.tiles(digest: digest, morning: morning, isModuleEnabled: { $0 != .sleep })
            #expect(sleepOff.map(\.id) == [.health, .readiness])
            let recoveryOff = TodayScoreRowPresentation.tiles(digest: digest, morning: morning, isModuleEnabled: { $0 != .recovery })
            #expect(recoveryOff.map(\.id) == [.health, .sleep])
        }
    }

    private final class ModuleOffNoAPI: APIClientProtocol, @unchecked Sendable {
        func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
            throw HLError.unknown("not stubbed")
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            throw HLError.unknown("not stubbed")
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

#endif
