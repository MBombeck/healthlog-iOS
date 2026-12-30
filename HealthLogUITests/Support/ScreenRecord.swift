import XCTest

/// What a recorded sweep writes beside each picture (#355), so a screen
/// can be rebuilt elsewhere from exact data. For `00-home-top.png`:
///
/// - `00-home-top.tree.json`: the accessibility tree at that moment. Each node
///   has `type`, `frame` (x, y, width, height in points) and, where they are
///   set, `id`, `label`, `value`, `title`, `placeholder`, `disabled`,
///   `selected` and `children`.
/// - `00-home-top.http.jsonl`: every request the app made since the picture
///   before, one JSON object a line, with its answer (`HermeticRecorder`). No
///   file means no request. `launch` is the same for all lines of one start of
///   the app, so a case that starts it twice stays readable: the picture
///   belongs to the last `launch` in its file.
/// - `00-home-top.fold.json`: the window's size and the Duo's fold in it, with
///   `active` in the book pose (`FoldProbe`, #351).
///
/// `HL_SWEEP_RECORD=1` turns it on (`TEST_RUNNER_HL_SWEEP_RECORD=1` for
/// `xcodebuild`); the app is then launched with `-uitest-record <folder>`.
@MainActor
struct ScreenRecord {
    let folder: URL

    /// `nil` unless the run asks for a record.
    init?(environment: [String: String], folder: String) {
        guard environment["HL_SWEEP_RECORD"] == "1", !folder.isEmpty else { return nil }
        self.folder = URL(fileURLWithPath: folder, isDirectory: true)
    }

    var launchArguments: [String] {
        ["-uitest-record", folder.path]
    }

    /// Ends the app of the case before, which could still write, and throws
    /// away the requests no picture took.
    func begin() throws {
        XCUIApplication().terminate()
        try ExchangeFile(folder: folder).discard()
        try FoldFile(folder: folder).discard()
    }

    /// Writes the files of the picture `name`. Returns what went wrong.
    func capture(_ name: String, of app: XCUIApplication) -> String? {
        var problems: [String] = []
        let treeFile = folder.appendingPathComponent("\(name).tree.json")
        // A tree that cannot be read must not leave an earlier run's in place.
        try? FileManager.default.removeItem(at: treeFile)
        do {
            let tree = try JSONSerialization.data(
                withJSONObject: Self.node(app.snapshot()), options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            )
            try tree.write(to: treeFile)
        } catch {
            problems.append("no tree: \(error)")
        }
        do {
            try ExchangeFile(folder: folder).move(beside: name)
        } catch {
            problems.append("requests not moved: \(error)")
        }
        do {
            try FoldFile(folder: folder).copy(beside: name)
        } catch {
            problems.append("fold not copied: \(error)")
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    private static func node(_ element: any XCUIElementSnapshot) -> [String: Any] {
        let frame = element.frame
        var node: [String: Any] = [
            "type": typeName(element.elementType),
            // A node that is not laid out reports an infinite frame, which JSON has no word for.
            "frame": [frame.minX, frame.minY, frame.width, frame.height].map { $0.isFinite ? Double($0) : -1 }
        ]
        let texts = [
            "id": element.identifier, "label": element.label, "title": element.title,
            "placeholder": element.placeholderValue ?? "", "value": element.value.map { String(describing: $0) } ?? ""
        ]
        for (key, text) in texts where !text.isEmpty {
            node[key] = text
        }
        if !element.isEnabled { node["disabled"] = true }
        if element.isSelected { node["selected"] = true }
        let children = element.children.map { Self.node($0) }
        if !children.isEmpty { node["children"] = children }
        return node
    }

    /// The names of `XCUIElement.ElementType`, which itself only prints a number.
    private static let typeNames: [XCUIElement.ElementType: String] = [
        .any: "any", .other: "other", .application: "application", .window: "window", .sheet: "sheet", .alert: "alert",
        .button: "button", .popUpButton: "popUpButton", .menuButton: "menuButton", .toggle: "toggle", .switch: "switch",
        .navigationBar: "navigationBar", .tabBar: "tabBar", .tabGroup: "tabGroup", .toolbar: "toolbar", .statusBar: "statusBar",
        .table: "table", .collectionView: "collectionView", .cell: "cell", .scrollView: "scrollView", .scrollBar: "scrollBar",
        .slider: "slider", .pageIndicator: "pageIndicator", .progressIndicator: "progressIndicator",
        .activityIndicator: "activityIndicator", .segmentedControl: "segmentedControl", .picker: "picker",
        .pickerWheel: "pickerWheel", .datePicker: "datePicker", .stepper: "stepper", .image: "image", .icon: "icon",
        .link: "link", .searchField: "searchField", .textField: "textField", .secureTextField: "secureTextField",
        .textView: "textView", .staticText: "staticText", .keyboard: "keyboard", .key: "key", .menu: "menu",
        .menuItem: "menuItem", .map: "map", .webView: "webView", .popover: "popover", .group: "group"
    ]

    private static func typeName(_ type: XCUIElement.ElementType) -> String {
        typeNames[type] ?? "type-\(type.rawValue)"
    }
}
