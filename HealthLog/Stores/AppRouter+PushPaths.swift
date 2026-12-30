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
            append(SeizureEventRoute(id: id), onto: .seizures)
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
        case let .captureKind(kind):
            requestMeasure(prefill: kind)
        case let .ownMetric(id, logs):
            openOwnMetric(id: id, logs: logs)
        default:
            break
        }
    }

    /// Pushes `value` onto the stack `destination` just opened on
    /// (``openSidebarDestination(_:)``): its own sidebar tab, or More behind
    /// its row.
    func append(_ value: some Hashable, onto destination: SidebarDestination) {
        if shellLayout.visibleSections.contains(destination) {
            var path = sectionPath(destination)
            path.append(value)
            sectionPaths[destination] = path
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
            append(route, onto: .checkups)
        }
    }

    /// #195: the series page a push opens on top of Vorsorge, only when
    /// the server is known to have the route; otherwise Vorsorge alone.
    nonisolated static func seriesRoute(id: String, seriesAvailable: Bool) -> TreatmentSeriesRoute? {
        seriesAvailable ? TreatmentSeriesRoute(id: id) : nil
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
