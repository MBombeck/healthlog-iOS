import Foundation
@testable import HealthLog
import Testing

/// `-uitest-record` (#355): the record beside a picture has to be exact,
/// or the Android port copies a mistake.
@Suite("Hermetic recorder: request and answer as they were (#355)")
struct HermeticRecorderTests {
    private func object(_ line: Data?) throws -> [String: Any] {
        let data = try #require(line)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("the folder is the word after the argument, and nothing is recorded without one")
    func folder() {
        #expect(HermeticRecorder.folder(in: ["app", "-uitest-record", "/out/a", "-x"])?.path == "/out/a")
        #expect(HermeticRecorder.folder(in: ["app", "-uitest-record"]) == nil)
        #expect(HermeticRecorder.folder(in: ["app", "-uitest-record", "-x"]) == nil)
        #expect(HermeticRecorder.folder(in: ["app"]) == nil)
    }

    @Test("a streamed body is read once and serves the fixtures and the record")
    func streamedBody() throws {
        var request = try URLRequest(url: #require(URL(string: "https://example.invalid/api/mood?day=1&tz=Europe%2FBerlin")))
        request.httpMethod = "POST"
        request.setValue("Bearer abc", forHTTPHeaderField: "Authorization")
        request.setValue("k-1", forHTTPHeaderField: "Idempotency-Key")
        let body = Data(#"{"score":4,"note":"\#(String(repeating: "x", count: 40000))"}"#.utf8)
        request.httpBodyStream = InputStream(data: body)

        let read = HermeticRecorder.withBody(request)
        #expect(read.httpBody == body)

        let entry = try object(HermeticRecorder.line(
            for: read, status: 201, contentType: "application/json", answer: Data(#"{"data":[1]}"#.utf8), at: Date(timeIntervalSince1970: 0)
        ))
        #expect(entry["launch"] as? String == HermeticRecorder.launch)
        #expect(entry["method"] as? String == "POST")
        #expect(entry["path"] as? String == "/api/mood")
        #expect(entry["query"] as? String == "day=1&tz=Europe%2FBerlin")
        #expect(entry["status"] as? Int == 201)
        #expect((entry["request"] as? [String: Any])?["score"] as? Int == 4)
        #expect((entry["response"] as? [String: Any])?["data"] as? [Int] == [1])
        let headers = try #require(entry["requestHeaders"] as? [String: String])
        #expect(headers["Authorization"] == "(set)")
        #expect(headers["Idempotency-Key"] == "k-1")
    }

    @Test("text stays text, bytes become base64, an empty request body is left out")
    func otherBodies() throws {
        let request = try URLRequest(url: #require(URL(string: "https://example.invalid/api/chat")))
        let stream = try object(HermeticRecorder.line(
            for: request, status: 200, contentType: "text/event-stream", answer: Data("data: hi\n\n".utf8), at: .now
        ))
        #expect(stream["response"] as? String == "data: hi\n\n")
        #expect(stream["request"] == nil)
        let bytes = try object(HermeticRecorder.line(
            for: request, status: 200, contentType: "image/png", answer: Data([0xFF, 0xD8, 0xFF]), at: .now
        ))
        #expect(bytes["response"] as? String == "base64:/9j/")
    }

    @Test("lines from many threads stay whole, also after the file is moved away")
    func parallelLines() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recorder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        await withTaskGroup(of: Void.self) { group in
            for index in 0 ..< 200 {
                group.addTask { HermeticRecorder.append(Data(#"{"n":\#(index)}"#.utf8), to: folder) }
            }
        }
        let file = folder.appendingPathComponent(HermeticRecorder.fileName)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 200)
        #expect(Set(lines).count == 200)

        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("00.http.jsonl"))
        HermeticRecorder.append(Data("{}".utf8), to: folder)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{}\n")
    }
}
