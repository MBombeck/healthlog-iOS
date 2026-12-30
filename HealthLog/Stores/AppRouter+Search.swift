import Foundation
import SwiftUI

/// The search over the record (#289): its one way in, and where a hit
/// opens in a wide window.
extension AppRouter {
    /// Cmd-F and the magnifier of More. A wide window has the field in its
    /// sidebar; otherwise the search is a page on the More stack.
    func requestSearch() {
        guard shellLayout.search else { return }
        if AuthenticatedShell.usesSidebar(sizeClass: shellLayout.sizeClass) {
            isSidebarSearchPresented = true
        } else {
            selectedTab = .more
            morePath = .init()
            morePath.append(MoreRoute.search)
        }
    }

    /// A hit chosen in the sidebar opens in its own place, with that place's
    /// list behind it: a visit under Visits, a medication on the medications
    /// tab. A page without a place of its own opens on More. (On the phone
    /// the search page pushes the hit, so back leads to the hits.)
    func openSearchPage(_ page: RecordSearchPage) {
        if case let .area(area) = page {
            openSidebarDestination(area)
        } else if let place = page.sidebarDestination {
            openSidebarDestination(place)
            append(page, onto: place)
        } else if case let .record(link) = page, link.kind == .medication {
            openMedicationDetail(for: .medication(id: link.recordID))
        } else {
            selectedTab = .more
            morePath = .init()
            morePath.append(page)
        }
    }
}
