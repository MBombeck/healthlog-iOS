#if DEBUG

    import SwiftUI

    /// **How often the heavy Insights pages ran their body (debug builds).**
    ///
    /// A page change in the pager must run the strip, the activation
    /// modifiers and the page that is built for the first time, never the
    /// body of a page that is already built: that body holds every chart of
    /// the page, and running it for the page that was left and the page that
    /// came, on each landing, is what made paging stutter (#204, after
    /// the Q2 fix of 1.6). `InsightsPagerRenderBudgetTests` reads these
    /// counts around a page change.
    ///
    /// One counter per host, handed to the pages through the environment.
    /// It used to be one static table for the whole process. Swift Testing
    /// runs suites side by side, and two of them host the Insights tab at
    /// the same time, so the bodies one test's host ran were counted against
    /// the other test's page change: the guard failed now and then for a
    /// page change that ran nothing. A host without a counter (the app
    /// itself, every other test) counts nothing.
    ///
    /// Not observable on purpose: a page that notes its body must not be
    /// run again by the note.
    @MainActor
    final class InsightsRenderCounter {
        private(set) var counts: [String: Int] = [:]

        func note(_ page: String) {
            counts[page, default: 0] += 1
        }

        func reset() {
            counts = [:]
        }
    }

    extension EnvironmentValues {
        /// The render counter of the host around this page; `nil` outside a
        /// test that asks for one.
        @Entry var insightsRenderCounter: InsightsRenderCounter?
    }

#endif
