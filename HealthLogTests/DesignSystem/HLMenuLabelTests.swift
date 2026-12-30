@testable import HealthLog
import SwiftUI
import Testing

/// #261: one label for menus, one glyph for "opens a choice menu".
@Suite("HLMenuLabel (#261)")
struct HLMenuLabelTests {
    @Test("A value takes the lines it needs; only a single word that keeps one line shrinks")
    @MainActor
    func wraps() throws {
        #expect(HLMenuLabel.lineLimit(keepsOneLine: false) == nil)
        #expect(HLMenuLabel.lineLimit(keepsOneLine: true) == 1)
        // The rescue dose's effect in a card on a 320 pt window.
        let value = Text(verbatim: "Wirkung: Anfall abgeschwächt")
        let narrow = try DesignContractMeasure.size(of: HLMenuLabel(value), width: 165, typeSize: .xxxLarge)
        let wide = try DesignContractMeasure.size(of: HLMenuLabel(value), width: 600, typeSize: .xxxLarge)
        #expect(narrow.height > wide.height * 1.5)
    }

    /// The glyph is written once, in the block; "unfolded" keeps its own.
    @Test("No screen draws a menu sign of its own")
    func oneGlyph() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for folder in ["HealthLog/Screens", "HealthLog/Components"] {
            let base = root.appendingPathComponent(folder)
            let files = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(!source.contains("\"chevron.up.chevron.down\""), "\(file.lastPathComponent)")
                #expect(!source.contains("\"chevron.down\""), "\(file.lastPathComponent)")
            }
        }
    }
}
