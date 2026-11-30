import Foundation
@testable import HealthLog
import Testing

// #204 (server 1.50, HealthLog#1570, `devices.ignored-fields`): the 201 of
// `POST /api/devices` names the Live Activity fields the server left out while
// the device registered with the rest, as `ignored: [{ field, code }]`.

@Suite("POST /api/devices: ignored fields")
struct DeviceRegistrationIgnoredFieldsTests {
    private func answer(_ json: String) throws -> DeviceRegistrationAnswer {
        try JSONDecoder().decode(DeviceRegistrationAnswer.self, from: Data(json.utf8))
    }

    @Test("the fields and codes are read beside the push block")
    func readsIgnored() throws {
        let parsed = try answer(#"""
        {"id":"d1","push":{"relayState":"bound"},"ignored":[
          {"field":"liveActivityStart","code":"devices.push.statement_stale"},
          {"field":"liveActivityTokens[2]","code":"devices.register.invalid_field"}]}
        """#)
        #expect(parsed.device?.relayState == .bound)
        #expect(parsed.ignored == [
            .init(field: "liveActivityStart", code: "devices.push.statement_stale"),
            .init(field: "liveActivityTokens[2]", code: "devices.register.invalid_field")
        ])
    }

    @Test("an answer without the field, or with one of another shape, names nothing")
    func tolerant() throws {
        #expect(try answer(#"{"id":"d1","push":null}"#).ignored.isEmpty)
        #expect(try answer(#"{"id":"d1","ignored":"liveActivityStart"}"#).ignored.isEmpty)
        #expect(try answer(#"{"id":"d1","ignored":[{"code":"x"},42,{"field":7}]}"#).ignored.isEmpty)
        // A field without a code still counts; an unknown code stays as named.
        let noCode = try answer(#"{"ignored":[{"field":"liveActivityPushToken"}]}"#)
        #expect(noCode.ignored == [.init(field: "liveActivityPushToken", code: nil)])
        // Bodiless and non-object answers still decode.
        #expect(try answer("null").ignored.isEmpty)
        #expect(try answer("[]").device == nil)
    }

    @Test("nothing that could be a token value is kept for the log")
    func neverAToken() throws {
        let token = String(repeating: "ab", count: 64)
        let parsed = try answer(#"""
        {"ignored":[{"field":"liveActivityTokens[0]","code":"\#(token)"},
                    {"field":"liveActivityStart token=\#(token)","code":"devices.push.token_mismatch"},
                    {"field":"liveActivityPushToken","code":"devices.push.bad_signature"}]}
        """#)
        // An over-long code is dropped, an entry whose field is not a name is left out.
        #expect(parsed.ignored == [
            .init(field: "liveActivityTokens[0]", code: nil),
            .init(field: "liveActivityPushToken", code: "devices.push.bad_signature")
        ])
        #expect(!parsed.ignored.contains { $0.field.contains(token) || ($0.code ?? "").contains(token) })
    }
}
