import SwiftUI

/// What the two shells hand over when the window turns from the sidebar to the
/// tab bar or back (#337). The router keeps the chosen place and its path;
/// the pages themselves are built anew, so what only they knew stands here.
/// It lives as long as the shell, so nothing outlives a sign-out.
@MainActor
final class ShellPageMemory {
    /// The Insights page and everything the pager has learned.
    let insightsPager = InsightsPagerModel()
    /// How far down Dashboard is read.
    let dashboard = HLScrollPlace()
}

extension EnvironmentValues {
    /// The shell's memory; `nil` outside the shell (tests, previews).
    @Entry var hlShellPageMemory: ShellPageMemory?
}
