import Foundation

/// The file the app writes its requests into while a sweep is recorded
/// (`HermeticRecorder`, #355), seen from the test: thrown away before a
/// case starts, moved beside each picture. Foundation only, so a unit test
/// holds it without a UI run.
struct ExchangeFile {
    /// The name `HermeticRecorder.fileName` has in the app.
    static let name = "_exchange.jsonl"

    let folder: URL

    private var file: URL {
        folder.appendingPathComponent(Self.name)
    }

    /// Throws away what an earlier case or an aborted run left behind, so the
    /// first picture of this case never carries another screen's requests.
    /// The app of the case before must be gone, or it writes on.
    func discard() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    /// Moves the requests since the picture before beside the picture `name`,
    /// over what an earlier run left there. No request, no file.
    func move(beside name: String) throws {
        let target = folder.appendingPathComponent("\(name).http.jsonl")
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.moveItem(at: file, to: target)
    }
}
