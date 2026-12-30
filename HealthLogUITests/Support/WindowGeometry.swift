import UIKit
import XCTest

/// Changing the window under a running app, for the cases that check what a
/// resize or a fold keeps (#337).
///
/// XCTest can turn the device but cannot size a window or fold the Duo, so
/// two drivers do it:
///
/// - **Resizing the iPad's window** is done by the test itself, the way a
///   person does it: the grabber at the window's bottom trailing corner is
///   dragged (`WindowDrag` says how far), and "fill" is asked for with
///   Globe-Control-F. An open keyboard covers the grabber and is put away
///   first. That needs the simulator in windowed apps (Settings, Multitasking
///   & Gestures); in full screen apps the window has no grabber, and the case
///   fails saying so.
/// - **Folding and opening the Duo**, and a resize the drag did not reach,
///   go to an operator. With `HL_GEOMETRY_DIR` set (through `xcodebuild` as
///   `TEST_RUNNER_HL_GEOMETRY_DIR`, one folder per run), the test writes the change
///   it wants as one line to `<dir>/request` (`fold 3`, `open 4`, `book 5`,
///   `width 620 6`; the number counts up per request) and waits until the
///   window shows it. Whoever runs the case acts on the line: the Duo's fold
///   and open buttons or the resize mode in Xcode's Device Hub, by hand or by
///   a script watching the file. Without the variable a case that needs the
///   operator is skipped: it runs on request, as the sweeps do.
///
/// Every step reports what the window reached, so a red case says whether the
/// app lost its state or the window never got there.
@MainActor
enum WindowGeometry {
    /// A change of the window a case asks for.
    enum Step: CustomStringConvertible {
        /// The window as wide as the 13-inch iPad across: 1376 pt.
        case wide
        /// A window this many points wide.
        case width(CGFloat)
        /// The Duo folded: the app on the outer display (466 pt).
        case fold
        /// The Duo open: the app on the inner display (669 or 951 pt).
        case open
        /// The Duo half open like a book: the inner display, with the fold
        /// dividing it. Only a recorded run can tell it from `open`
        /// (`foldFile`).
        case book

        var description: String {
            switch self {
            case .wide: "wide"
            case let .width(width): "width-\(Int(width))"
            case .fold: "fold"
            case .open: "open"
            case .book: "book"
            }
        }
    }

    /// Where the app says how the fold lies (`FoldProbe`), set by a recorded
    /// run. Without it `open` takes any open Duo and `book` is never reached.
    static var foldFile: FoldFile?

    /// The window of the 13-inch iPad across, the start of the resize cases.
    static let wideWidth: CGFloat = 1376
    /// How far a dragged width may miss its target. The grabber sits a few
    /// points inside the corner, and the system may round the size.
    static let widthTolerance: CGFloat = 16
    /// Narrower than this on a phone is the folded Duo's outer display
    /// (466 pt); the inner display is 669 pt upright and 951 across.
    static let foldedMaximumWidth: CGFloat = 560
    /// How far inside the window's corner the drag takes hold, one value per
    /// try: the grabber is a small target whose exact place is the system's.
    static let grabInsets: [CGFloat] = [6, 12, 3, 18]
    /// How long the operator has for one change.
    static let operatorTimeout: TimeInterval = 180

    /// The operator's folder, or `nil` when the run has no operator.
    static var operatorDirectory: URL? {
        guard let path = ProcessInfo.processInfo.environment["HL_GEOMETRY_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The screen's size in points: SpringBoard's window covers it.
    static var screenSize: CGSize {
        XCUIApplication(bundleIdentifier: "com.apple.springboard").windows.firstMatch.frame.size
    }

    /// The Duo is the only phone whose window is wider than 460 pt (the Pro
    /// Max is 440): 466 folded, 669 or 951 open.
    static func deviceIsDuo(_ app: XCUIApplication) -> Bool {
        !AdaptiveShell.deviceIsPad && AdaptiveShell.windowFrame(in: app).width > 460
    }

    /// Whether the window shows what `step` asks for.
    static func reached(_ step: Step, width: CGFloat) -> Bool {
        switch step {
        case .wide: width >= wideWidth - widthTolerance
        case let .width(target): abs(width - target) <= widthTolerance
        case .fold: width > 0 && width < foldedMaximumWidth
        case .open: width >= foldedMaximumWidth && foldFile?.pose != .book
        case .book: width >= foldedMaximumWidth && foldFile?.pose == .book
        }
    }

    /// Brings the window to `step` and waits until it has settled. Reports
    /// whether it got there; the reached width is in the activity log.
    @discardableResult
    static func apply(_ step: Step, to app: XCUIApplication) -> Bool {
        XCTContext.runActivity(named: "Window to \(step)") { activity in
            if reached(step, width: settledWidth(of: app)) { return true }
            switch step {
            case .wide:
                fill(app)
                pull(app, toWidth: screenSize.width, until: step)
            case let .width(target):
                pull(app, toWidth: target, until: step)
            case .fold, .open, .book:
                break
            }
            if !reached(step, width: settledWidth(of: app)), operatorDirectory != nil {
                ask(step, app: app)
            }
            let width = settledWidth(of: app)
            let note = XCTAttachment(string: "asked \(step), the window is \(Int(width)) pt wide")
            note.lifetime = .keepAlways
            activity.add(note)
            return reached(step, width: width)
        }
    }

    // MARK: - Drivers

    /// Globe-Control-F, "fill" in the window menu of iPadOS 26.
    private static func fill(_ app: XCUIApplication) {
        app.typeKey("f", modifierFlags: [.function, .control])
    }

    /// Drags until the window shows `step`, measuring it anew before each try.
    /// A window that was filled can sit still under the drag; Globe-Control-R
    /// gives it back the free size it had, and the next try takes hold.
    private static func pull(_ app: XCUIApplication, toWidth width: CGFloat, until step: Step) {
        for inset in grabInsets {
            let before = settledWidth(of: app)
            if reached(step, width: before) { return }
            hideKeyboard(in: app)
            drag(app, toWidth: width, inset: inset)
            if abs(settledWidth(of: app) - before) < 1 {
                app.typeKey("r", modifierFlags: [.function, .control])
            }
        }
    }

    /// Drags the grabber at the window's bottom trailing corner sideways so
    /// the window becomes `width` wide. The points are measured from the
    /// app's own frame, so the drag lands on the system's corner in whatever
    /// orientation the screen reports.
    private static func drag(_ app: XCUIApplication, toWidth width: CGFloat, inset: CGFloat) {
        let window = AdaptiveShell.windowFrame(in: app)
        guard window.width > 0 else { return }
        let frame = app.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: window.maxX - frame.minX - inset, dy: window.maxY - frame.minY - inset))
        let travel = WindowDrag.travel(of: window, toWidth: width, screenWidth: screenSize.width)
        start.press(
            forDuration: 0.6,
            thenDragTo: start.withOffset(CGVector(dx: travel, dy: 0)),
            withVelocity: .slow,
            thenHoldForDuration: 0.6
        )
    }

    /// Puts an open keyboard away with its own key. It stands over the
    /// window's bottom edge, so a drag that starts there types instead of
    /// taking the grabber.
    private static func hideKeyboard(in app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        let key = app.keyboards.buttons.matching(NSPredicate(
            format: "identifier IN %@ OR label IN %@",
            ["dismiss", "Hide keyboard"],
            ["Hide keyboard", "Dismiss", "Tastatur ausblenden", "Verberg toetsenbord", "Ocultar teclado", "키보드 가리기"]
        )).firstMatch
        if key.exists, key.isHittable { key.tap() }
        if !app.keyboards.firstMatch.waitForNonExistence(timeout: 3) {
            XCTContext.runActivity(named: "The keyboard stays open over the window's grabber") { activity in
                let tree = XCTAttachment(string: app.keyboards.firstMatch.debugDescription)
                tree.lifetime = .keepAlways
                activity.add(tree)
            }
        }
    }

    /// Counts the operator's requests, so each one reads as new.
    private static var requestNumber = 0

    /// Writes `step` for the operator and waits until the window shows it.
    private static func ask(_ step: Step, app: XCUIApplication) {
        guard let directory = operatorDirectory else { return }
        requestNumber += 1
        let line = switch step {
        case .wide: "width \(Int(wideWidth)) \(requestNumber)"
        case let .width(width): "width \(Int(width)) \(requestNumber)"
        case .fold: "fold \(requestNumber)"
        case .open: "open \(requestNumber)"
        case .book: "book \(requestNumber)"
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? (line + "\n").write(to: directory.appendingPathComponent("request"), atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(operatorTimeout)
        while Date() < deadline, !reached(step, width: AdaptiveShell.windowFrame(in: app).width) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        try? "done \(requestNumber)\n".write(to: directory.appendingPathComponent("request"), atomically: true, encoding: .utf8)
    }

    /// The window's width once it has stopped changing for half a second,
    /// plus a moment for the page to lay out at the new width.
    static func settledWidth(of app: XCUIApplication, timeout: TimeInterval = 6) -> CGFloat {
        var last = AdaptiveShell.windowFrame(in: app).width
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            let now = AdaptiveShell.windowFrame(in: app).width
            if now == last, now > 0 { break }
            last = now
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        return AdaptiveShell.windowFrame(in: app).width
    }
}
