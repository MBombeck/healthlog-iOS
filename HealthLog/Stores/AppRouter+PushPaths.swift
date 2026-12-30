import Foundation

/// The More-stack screens a link opens. Split out of
/// `AppRouter.swift` (file length and the `applyImmediate` complexity budget):
/// `healthlog://settings/notifications` and the four screens only a push `url`
/// names (``DeepLinkRoute/fromPushPath(_:)``) all land on the More tab with the
/// real back stack behind them.
extension AppRouter {
    func applyMoreStackRoute(_ route: DeepLinkRoute) {
        switch route {
        case .settingsNotifications:
            openSettings(.notifications)
        case .settingsSecurity:
            openSettings(.security)
        case .settingsIntegrations:
            requestSettingsIntegrations()
        case .checkups:
            focusedVisitId = nil
            openSidebarDestination(.checkups)
        case let .checkupsVisit(id):
            // VISIT — `/checkups?visit=<id>`: Vorsorge, whose "Nächster
            // Termin" shows that visit while it is booked.
            focusVisit(id)
            openSidebarDestination(.checkups)
        case let .checkupsSeries(id):
            openSeries(id)
        case .cycle:
            openSidebarDestination(.cycle)
        case .timeline:
            timeline.noteOpened()
            openSidebarDestination(.timeline)
        case .seizures:
            openSidebarDestination(.seizures)
        case let .seizureEvent(id):
            openSidebarDestination(.seizures)
            appendToSeizures(SeizureEventRoute(id: id))
        case .labs:
            openSidebarDestination(.labs)
        default:
            applyMoreRowRoute(route)
        }
    }

    /// The More rows a link opens directly (#193: "About me", where the
    /// emergency card's Wallet card is), and what a widget's slot opens on
    /// Home (#379).
    private func applyMoreRowRoute(_ route: DeepLinkRoute) {
        switch route {
        case .aboutMe:
            selectedTab = .more
            morePath = .init()
            morePath.append(MoreRoute.aboutMe)
        case let .score(ring):
            requestScore(ring)
        case .capture:
            requestCapture()
        default:
            break
        }
    }

    /// Pushes `value` onto the stack the diary just opened on: its own
    /// sidebar tab, or More behind the diary's row.
    private func appendToSeizures(_ value: some Hashable) {
        if shellLayout.visibleSections.contains(.seizures) {
            var path = sectionPath(.seizures)
            path.append(value)
            sectionPaths[.seizures] = path
        } else {
            morePath.append(value)
        }
    }

    /// #195: `/checkups?series=<id>`, Vorsorge with that series on top
    /// when the server is known to have series.
    private func openSeries(_ id: String) {
        focusedVisitId = nil
        openSidebarDestination(.checkups)
        if let route = Self.seriesRoute(id: id, seriesAvailable: TreatmentSeriesCapability.isAvailable()) {
            appendToCheckups(route)
        }
    }

    /// #195: the series page a push opens on top of Vorsorge, only when
    /// the server is known to have the route; otherwise Vorsorge alone.
    nonisolated static func seriesRoute(id: String, seriesAvailable: Bool) -> TreatmentSeriesRoute? {
        seriesAvailable ? TreatmentSeriesRoute(id: id) : nil
    }

    /// Pushes `value` onto the stack Vorsorge just opened on: its own sidebar
    /// tab, or More behind its row.
    private func appendToCheckups(_ value: some Hashable) {
        if shellLayout.visibleSections.contains(.checkups) {
            var path = sectionPath(.checkups)
            path.append(value)
            sectionPaths[.checkups] = path
        } else {
            morePath.append(value)
        }
    }

    /// VISIT — name the visit "Nächster Termin" on Vorsorge shows next
    /// (``NextVisitSection``); it falls back to the soonest when that visit is
    /// no longer booked.
    func focusVisit(_ id: String?) {
        focusedVisitId = id
    }

    /// Cmd-,: Settings on the More stack, the way its row opens them. More
    /// is built in every layout (the tab of the bar, the foot of the
    /// sidebar), so no resolution is needed.
    func requestSettings() {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
    }

    /// Mehr, Einstellungen, then `leaf`.
    private func openSettings(_ leaf: SettingsRoute) {
        selectedTab = .more
        morePath = .init()
        morePath.append(SettingsRoute.root)
        morePath.append(leaf)
    }
}
