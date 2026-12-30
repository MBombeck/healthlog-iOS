#if DEBUG
    import Foundation

    /// `-uitest-record <folder>`: every request the hermetic world answers is
    /// written down with its answer (#355), as one JSON line each in
    /// `<folder>/_exchange.jsonl`. `QASweepScreenshotsTest.shot(_:)` moves the
    /// file beside each picture, so a picture, its element tree and the
    /// requests that led to it lie together. The Android port reads them as
    /// its reference per screen. The folder is on the Mac: the simulator shares
    /// its `/tmp`.
    ///
    /// Foundation only, because the port also compiles the `Hermetic*` files on
    /// the Mac, next to `HealthLogCore`.
    enum HermeticRecorder {
        static let launchArgument = "-uitest-record"
        static let fileName = "_exchange.jsonl"

        /// The folder of this launch, `nil` when nothing is recorded.
        static let folder = folder(in: ProcessInfo.processInfo.arguments)

        /// Tells this start of the app from the others in a file: two starts
        /// between two pictures write into the same one.
        static let launch = UUID().uuidString

        static func folder(in arguments: [String]) -> URL? {
            guard let index = arguments.firstIndex(of: launchArgument), index + 1 < arguments.count,
                  !arguments[index + 1].hasPrefix("-") else { return nil }
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }

        /// The request with its body read out of the stream `URLSession` puts it
        /// in. The stream can be read once, so the fixtures and the record both
        /// take the body from here.
        static func withBody(_ request: URLRequest) -> URLRequest {
            guard request.httpBody == nil, let stream = request.httpBodyStream else { return request }
            stream.open()
            defer { stream.close() }
            var body = Data()
            var chunk = [UInt8](repeating: 0, count: 16384)
            while case let count = stream.read(&chunk, maxLength: chunk.count), count > 0 {
                body.append(chunk, count: count)
            }
            var read = request
            read.httpBody = body
            return read
        }

        /// One line of the record. Credentials are named, not written, although
        /// the fixture world only holds made-up ones.
        static func line(for request: URLRequest, status: Int, contentType: String, answer: Data, at date: Date) -> Data? {
            let secret: Set = ["authorization", "cookie"]
            let headers = (request.allHTTPHeaderFields ?? [:]).reduce(into: [String: String]()) { all, field in
                all[field.key] = secret.contains(field.key.lowercased()) ? "(set)" : field.value
            }
            let components = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            var entry: [String: Any] = [
                "launch": launch,
                "at": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date),
                "method": request.httpMethod ?? "GET",
                "path": components?.path ?? "/",
                "requestHeaders": headers,
                "status": status,
                "contentType": contentType,
                "response": readable(answer)
            ]
            if let query = components?.percentEncodedQuery { entry["query"] = query }
            if let body = request.httpBody, !body.isEmpty { entry["request"] = readable(body) }
            return try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes])
        }

        /// JSON as JSON, other text as text, the rest as base64.
        private static func readable(_ data: Data) -> Any {
            if let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) { return json }
            return String(data: data, encoding: .utf8) ?? "base64:" + data.base64EncodedString()
        }

        private static let lock = NSLock()

        /// `tail` is the rest of an answer that comes in two parts.
        static func record(_ request: URLRequest, status: Int, contentType: String, answer: Data, tail: Data?) {
            guard let folder else { return }
            let whole = answer + (tail ?? Data())
            guard let line = line(for: request, status: status, contentType: contentType, answer: whole, at: .now) else { return }
            append(line, to: folder)
        }

        /// The file is opened anew for each line, because the test moves it away
        /// between two pictures.
        static func append(_ line: Data, to folder: URL) {
            lock.withLock {
                let file = folder.appendingPathComponent(fileName)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: file.path) {
                    FileManager.default.createFile(atPath: file.path, contents: nil)
                }
                guard let handle = try? FileHandle(forWritingTo: file) else { return }
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line + Data("\n".utf8))
            }
        }
    }
#endif
