import CoreGraphics
import Foundation
@testable import HealthLog
import Testing

/// The parts of the UI test scaffold that need no UI, compiled
/// into this target as well (`project.yml`) so they are held without a UI run.
@Suite("Test output folders: one per run")
struct TestOutputTests {
    @Test("two runs beside each other never share a folder")
    func runsStayApart() {
        let first = TestOutput.directory("rings", environment: ["HL_TEST_RUN": "a-1", "SIMULATOR_UDID": "SIM"])
        let second = TestOutput.directory("rings", environment: ["HL_TEST_RUN": "b-2", "SIMULATOR_UDID": "SIM"])
        #expect(first != second)
        #expect(first.path == "/tmp/hl-test-out/a-1/rings")
    }

    @Test("without the gate the simulator tells the runs apart, without either the process")
    func fallbacks() {
        #expect(TestOutput.run(in: ["SIMULATOR_UDID": "SIM"]) == "SIM")
        #expect(TestOutput.run(in: ["HL_TEST_RUN": "", "SIMULATOR_UDID": "SIM"]) == "SIM")
        #expect(TestOutput.run(in: [:]) == "process-\(ProcessInfo.processInfo.processIdentifier)")
    }

    @Test("a folder the caller names is taken as it is, an empty name is none")
    func namedFolder() {
        let named = TestOutput.directory("rings", override: "OUT", environment: ["OUT": "/tmp/mine", "HL_TEST_RUN": "a"])
        #expect(named.path == "/tmp/mine")
        let empty = TestOutput.directory("rings", override: "OUT", environment: ["OUT": "", "HL_TEST_RUN": "a"])
        #expect(empty.path == "/tmp/hl-test-out/a/rings")
    }
}

@Suite("Window drag: how far the grabber moves (#337)")
struct WindowDragTests {
    private let screen: CGFloat = 1376

    /// What the 13-inch iPad did with a centred window: two points of width
    /// for each point of travel, the middle where it was, never under 375.
    private func dragged(_ window: CGRect, by travel: CGFloat) -> CGRect {
        let width = max(375, window.width + 2 * travel)
        return CGRect(x: window.midX - width / 2, y: 0, width: width, height: window.height)
    }

    @Test("the full window goes to 620 pt in one drag, and back")
    func fullToFreeAndBack() {
        let full = CGRect(x: 0, y: 0, width: 1376, height: 1032)
        let narrow = dragged(full, by: WindowDrag.travel(of: full, toWidth: 620, screenWidth: screen))
        #expect(narrow.width == 620)
        let wide = dragged(narrow, by: WindowDrag.travel(of: narrow, toWidth: 1376, screenWidth: screen))
        #expect(wide.width == 1376)
    }

    @Test("from the smallest window the second try lands, where the old rule overshot to 859")
    func fromTheSmallest() {
        let smallest = CGRect(x: 500.5, y: 0, width: 375, height: 1032)
        let next = dragged(smallest, by: WindowDrag.travel(of: smallest, toWidth: 620, screenWidth: screen))
        #expect(next.width == 620)
    }

    @Test("a window beside the middle keeps its leading edge: point for point")
    func besideTheMiddle() {
        let window = CGRect(x: 40, y: 60, width: 900, height: 800)
        #expect(WindowDrag.travel(of: window, toWidth: 620, screenWidth: screen) == -280)
    }

    @Test("the grabber never leaves the screen")
    func staysOnScreen() {
        let window = CGRect(x: 600, y: 0, width: 700, height: 800)
        #expect(WindowDrag.travel(of: window, toWidth: 1376, screenWidth: screen) == 76)
    }
}

@Suite("Exchange file: a picture only gets its own requests (#355)")
struct ExchangeFileTests {
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("exchange-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func text(_ name: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    @Test("what the case before left behind is thrown away, not given to the next picture")
    func leftoverIsDiscarded() throws {
        try withFolder { folder in
            let file = folder.appendingPathComponent(HermeticRecorder.fileName)
            try Data("old\n".utf8).write(to: file)
            let exchange = ExchangeFile(folder: folder)
            try exchange.discard()
            HermeticRecorder.append(Data("new".utf8), to: folder)
            try exchange.move(beside: "00-home-top")
            #expect(text("00-home-top.http.jsonl", in: folder) == "new\n")
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test("a picture without a request has no file, also where an earlier run left one")
    func noRequestNoFile() throws {
        try withFolder { folder in
            let exchange = ExchangeFile(folder: folder)
            try exchange.discard()
            try Data("old\n".utf8).write(to: folder.appendingPathComponent("00.http.jsonl"))
            try exchange.move(beside: "00")
            #expect(text("00.http.jsonl", in: folder) == nil)
        }
    }
}

@Suite("Scroll landmarks: what marks Dashboard's scroll position (#337)")
struct ScrollLandmarksTests {
    private let window = CGRect(x: 0, y: 0, width: 1376, height: 1032)

    private func element(_ id: String, y: CGFloat, height: CGFloat = 200, x: CGFloat = 400) -> ScrollLandmarks.Element {
        .init(id: id, frame: CGRect(x: x, y: y, width: 400, height: height))
    }

    @Test("only parts with their middle in the window count, never the bar or the greeting")
    func onScreen() {
        let marks = ScrollLandmarks.visible(among: [
            element("dashboard.greeting", y: 20), element("dashboard.profile.avatar", y: 0, height: 44),
            element("more.row.labs", y: 300), element("dashboard.lead", y: -150),
            element("tile.weight.withChart", y: 300), element("dashboard.asks", y: 900),
            element("dashboard.rhythmEvents.tile", y: 950)
        ], in: window)
        #expect(marks == ["dashboard.asks", "tile.weight.withChart"])
    }

    @Test("a part over several screens and a metric in two places mark no position")
    func ambiguous() {
        let marks = ScrollLandmarks.visible(among: [
            element("dashboard.charts", y: -800, height: 2600),
            element("tile.weight.withChart", y: 100), element("tile.weight.withChart", y: 1400),
            element("tile.steps.withChart", y: 500), element("tile.steps.withChart", y: 520, height: 40)
        ], in: window)
        #expect(marks == ["tile.steps.withChart"])
    }
}

@Suite("Fold file: which pose the Duo stands in (#351)")
struct FoldFileTests {
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func write(_ regions: [FoldProbe.Record.Region], to folder: URL) {
        FoldProbe.write(.init(width: 951, height: 669, regions: regions), to: folder)
    }

    @Test("only an active fold is the book pose; flat, folded and other devices are not")
    func pose() throws {
        try withFolder { folder in
            let file = FoldFile(folder: folder)
            #expect(file.pose == nil)
            write([], to: folder)
            #expect(file.pose == .undivided)
            write([.init(x: 455, y: 0, width: 40, height: 669, active: false)], to: folder)
            #expect(file.pose == .undivided)
            write([.init(x: 455, y: 0, width: 40, height: 669, active: true)], to: folder)
            #expect(file.pose == .book)
            try file.discard()
            #expect(file.pose == nil)
        }
    }

    @Test("every picture gets the fold, although the app wrote it once")
    func copies() throws {
        try withFolder { folder in
            write([], to: folder)
            let file = FoldFile(folder: folder)
            try file.copy(beside: "01")
            try file.copy(beside: "02")
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("01.fold.json").path))
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("02.fold.json").path))
            try file.discard()
            try file.copy(beside: "02")
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("02.fold.json").path))
        }
    }
}

@Suite("Sweep display: what a tag asks for (#350)")
struct SweepDisplayTests {
    @Test("the tag names pose, window, account, light and text size")
    func parts() {
        let book = SweepDisplay(environmentValue: "duo-book-landscape")
        #expect(book.pose == .book && book.wantsLandscape == true && book.wantsLight == true && !book.isThin)
        let window = SweepDisplay(environmentValue: "ipad13-window620-landscape-thin")
        #expect(window.windowWidth == 620 && window.pose == nil && window.isThin)
        #expect(SweepDisplay(environmentValue: "duo-inner-portrait-dark").pose == .flat)
        #expect(SweepDisplay(environmentValue: "duo-inner-portrait-dark").wantsLight == false)
        let large = SweepDisplay(environmentValue: "ipad13-landscape-thin-ax3")
        #expect(large.isAX3 && !large.isAX5 && large.isThin)
    }

    @Test("a display that names no window leaves it as it is", arguments: ["", "iphone", "ipad13-ax5", "ipadmini"])
    func noWindow(tag: String) {
        let display = SweepDisplay(environmentValue: tag)
        #expect(display.pose == nil && display.windowWidth == nil)
    }
}
