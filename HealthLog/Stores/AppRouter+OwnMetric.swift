import SwiftUI

extension AppRouter {
    /// `healthlog://own-metric/<id>` (#369): the page of a metric the
    /// person defined, on top of the measurements it belongs to.
    func openOwnMetric(id: String, logs: Bool) {
        openSidebarDestination(.measurements)
        let route = OwnMetricRoute(id: id, logs: logs)
        if shellLayout.visibleSections.contains(.measurements) {
            var path = sectionPath(.measurements)
            path.append(route)
            sectionPaths[.measurements] = path
        } else {
            morePath.append(route)
        }
    }
}

/// One of the person's own metrics, opened by a link. `logs` opens the form
/// for a new value over its page.
struct OwnMetricRoute: Hashable {
    let id: String
    let logs: Bool
}
