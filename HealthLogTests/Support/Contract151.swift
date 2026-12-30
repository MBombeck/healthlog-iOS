import Foundation
@testable import HealthLog

/// The examples of the server's 1.51.0 contract notes
/// (`HealthLogTests/Fixtures/ServerContracts/v1.51.0`). The folders `ahbatch`,
/// `bpweek`, `sideeffects`, `small` and `visitq` hold the files the server
/// writes from its own tests, as they came.
enum Contract151 {
    /// What stands under `data` of an answer.
    static func answer<Value: Decodable>(_ name: String, as _: Value.Type = Value.self) throws -> Value {
        try JSONDecoder.hlDefault.decode(Envelope<Value>.self, from: body("\(name).response.json")).data
    }

    /// The error an answer with this body and status becomes.
    static func refusal(_ name: String, status: Int) throws -> HLError {
        let meta = try JSONDecoder.hlDefault.decode(Refusal.self, from: body("\(name).response.json"))
        return .server(status: status, code: meta.meta.errorCode, message: meta.error)
    }

    /// The bytes a body has to go out as.
    static func request(_ name: String) throws -> String {
        try sent(file("\(name).request.json")).trimmingCharacters(in: .newlines)
    }

    /// The bytes a request carries.
    static func sent(_ body: Data?) -> String {
        body.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }

    /// Whether `sent` says the same as the request of an example, whatever the
    /// order of its keys.
    static func matches(_ sent: Data?, _ name: String) throws -> Bool {
        try normalized(sent ?? Data()) == normalized(body("\(name).request.json"))
    }

    private static func normalized(_ json: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: json), options: .sortedKeys)
    }

    /// The JSON body of an example. Two of the notes wrap it with its route or
    /// its status.
    static func body(_ name: String) throws -> Data {
        let whole = try file(name)
        guard let wrapped = try JSONSerialization.jsonObject(with: whole) as? [String: Any],
              let body = wrapped["body"], wrapped["status"] != nil || wrapped["method"] != nil else { return whole }
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func file(_ name: String, from source: String = #filePath) throws -> Data {
        let tests = URL(fileURLWithPath: source).deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: tests.appendingPathComponent("Fixtures/ServerContracts/v1.51.0/\(name)"))
    }

    private struct Envelope<Value: Decodable>: Decodable {
        let data: Value
    }

    private struct Refusal: Decodable {
        struct Meta: Decodable { let errorCode: String }
        let error: String
        let meta: Meta
    }
}
