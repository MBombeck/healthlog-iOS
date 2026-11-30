import Foundation
import Testing

/// **A score ring draws its score, never a rewound arc.**
///
/// The store pictures of 1.7 (30 Nov 2026) showed rings without their arc
/// on the iPad: the health ring in en, nl and ko, readiness in other runs.
/// The ring's appear sweep wrote 0 and then, animated, the score. The app's
/// log on the iPad showed the `Canvas` drawn with 0 right after `onAppear`
/// and not drawn again for the animated write; only a later layout of the
/// row (the morning read arriving) drew the real arc, so the ring that
/// joined the row last kept its bare track. A hosted test cannot see it:
/// rendering a layer draws the current state, the screen kept the stale one.
/// So the rule is read from the source: the arc is the ring's `fraction`, and
/// no appear or animated write stands between the score and the `Canvas`.
@Suite("Score ring: the arc is the score")
struct HLScoreRingArcRuleTests {
    private static func ringCode(file: String = #filePath) throws -> String {
        // <repo>/HealthLogTests/DesignSystem/<this file> → <repo>
        let root = URL(fileURLWithPath: file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("HealthLog/DesignSystem/HLScoreRing.swift"),
            encoding: .utf8
        )
        // Without comments, so the reason named in a comment is not a use.
        return source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { line[line.startIndex ..< $0.lowerBound] } ?? line }
            .joined(separator: "\n")
    }

    @Test("the Canvas draws the ring's own fraction")
    func canvasDrawsFraction() throws {
        let code = try Self.ringCode()
        #expect(code.contains("Canvas {"))
        #expect(code.contains("fraction: fraction,"))
    }

    @Test("no appear sweep, no animated arc, no arc state")
    func noRewind() throws {
        let code = try Self.ringCode()
        for banned in [".onAppear", "withAnimation", "animatedFraction", "@State"] {
            #expect(!code.contains(banned), "\(banned) is back in HLScoreRing")
        }
    }
}
