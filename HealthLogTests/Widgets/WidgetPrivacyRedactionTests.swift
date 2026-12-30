#if !SWIFT_PACKAGE

    import Foundation
    import Testing

    /// **Every health widget redacts its values on a locked device (#276).**
    ///
    /// The compliance widget painted its ring value and the "x of y doses" line
    /// on the Lock Screen while its siblings (next dose, health score, mood,
    /// measurement) already marked their values `.privacySensitive()`. The
    /// widget views live in the extension target, which the unit tests cannot
    /// import, so this reads the sources: each widget that shows health data
    /// keeps at least the redactions it has today.
    @Suite("Health widgets redact on a locked device (#276)")
    struct WidgetPrivacyRedactionTests {
        static func repoRoot() -> URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // Widgets
                .deletingLastPathComponent() // HealthLogTests
                .deletingLastPathComponent() // repo
        }

        static func redactions(in relativePath: String) throws -> Int {
            let source = try String(
                contentsOf: repoRoot().appendingPathComponent(relativePath), encoding: .utf8
            )
            return source.components(separatedBy: ".privacySensitive()").count - 1
        }

        /// File and the least number of redacted values it must keep.
        static let floors: [(String, Int)] = [
            // The Lock Screen sizes redact inside the shared blocks.
            ("HealthLog/WidgetShared/WidgetBlocks.swift", 5),
            // Every number of "My rings" and "My overview" is this one view.
            ("HealthLog/WidgetShared/WidgetRingBlocks.swift", 1),
            ("HealthLogWidgets/ComplianceWidget.swift", 2),
            ("HealthLogWidgets/NextDoseWidget.swift", 1),
            ("HealthLogWidgets/HealthScoreWidget.swift", 1),
            ("HealthLogWidgets/MoodWidget.swift", 2)
        ]

        @Test("each health widget keeps its privacySensitive values", arguments: floors.map(\.0))
        func widgetKeepsItsRedactions(path: String) throws {
            let floor = try #require(Self.floors.first { $0.0 == path }?.1)
            #expect(try Self.redactions(in: path) >= floor, "\(path) lost a .privacySensitive() redaction")
        }

        @Test("the compliance widget redacts the ring and the dose line")
        func complianceRedactsEveryValue() throws {
            let source = try String(
                contentsOf: Self.repoRoot().appendingPathComponent("HealthLogWidgets/ComplianceWidget.swift"),
                encoding: .utf8
            )
            // Each value-bearing view is followed by its redaction before the
            // next view starts.
            for anchor in ["WidgetRing(", "Text(dosesLabel)"] {
                let start = try #require(source.range(of: anchor), "missing \(anchor)")
                let tail = source[start.upperBound...]
                let redaction = try #require(tail.range(of: ".privacySensitive()"), "\(anchor) is not redacted")
                let between = tail[..<redaction.lowerBound]
                #expect(!between.contains("Text("), "\(anchor) is not redacted before the next text")
                #expect(!between.contains("Gauge("), "\(anchor) is not redacted before the gauge")
            }
        }
    }

#endif
