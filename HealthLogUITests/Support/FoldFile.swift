import Foundation

/// The file the app writes the Duo's fold into while a sweep is recorded
/// (`FoldProbe`, #351), seen from the test. Foundation only, so a unit
/// test holds it without a UI run.
struct FoldFile {
    /// The name `FoldProbe.fileName` has in the app.
    static let name = "_fold.json"

    enum Pose: Equatable {
        /// Open, with the fold dividing the window.
        case book
        /// The app sees no division: flat, folded, or a device without a fold.
        case undivided
    }

    let folder: URL

    private var file: URL {
        folder.appendingPathComponent(Self.name)
    }

    /// What the app last said, `nil` while it has said nothing.
    var pose: Pose? {
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let regions = record["regions"] as? [[String: Any]] else { return nil }
        return regions.contains { $0["active"] as? Bool == true } ? .book : .undivided
    }

    /// Throws away what an earlier case left, so it never answers for this one.
    func discard() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    /// Copies the fold beside the picture `name`. Copied, not moved: the app
    /// only writes again when something changes.
    func copy(beside name: String) throws {
        let target = folder.appendingPathComponent("\(name).fold.json")
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.copyItem(at: file, to: target)
    }
}
