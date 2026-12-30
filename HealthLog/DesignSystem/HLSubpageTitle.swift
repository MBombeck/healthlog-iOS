import SwiftUI

extension EnvironmentValues {
    /// The name an ``HLPage`` heads itself with in the detail column of an
    /// ``HLListDetail``; `nil` everywhere else. Set by
    /// ``SwiftUI/View/hlSubpageTitle(_:)`` only.
    @Entry var hlColumnHeading: Text?
}

public extension View {
    /// The title of a page under a list, such as a settings page. Pushed on
    /// its own it is the inline title of the bar. In the detail column beside
    /// its list the bar belongs to the list, so the page takes the name as
    /// the ``HLColumnHeader`` at the top of its ``HLPage``.
    func hlSubpageTitle(_ title: LocalizedStringKey) -> some View {
        modifier(HLSubpageTitleModifier(title: Text(title)))
    }

    /// ``hlSubpageTitle(_:)`` for a name made at run time (an episode, a
    /// workout).
    func hlSubpageTitle(verbatim title: String) -> some View {
        modifier(HLSubpageTitleModifier(title: Text(verbatim: title)))
    }
}

private struct HLSubpageTitleModifier: ViewModifier {
    let title: Text
    @Environment(\.hlIsDetailColumn) private var isDetailColumn

    func body(content: Content) -> some View {
        // In the column the bar keeps the title of the list: no title of its
        // own, not even an empty one, which would take the list's away.
        if isDetailColumn {
            content.environment(\.hlColumnHeading, title)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The column's name at the top of an ``HLPage``, where the page stands in a
/// detail column and names itself with ``SwiftUI/View/hlSubpageTitle(_:)``.
struct HLPageColumnHeading: View {
    @Environment(\.hlColumnHeading) private var heading

    var body: some View {
        if let heading {
            HLColumnHeader(text: heading)
        }
    }
}
