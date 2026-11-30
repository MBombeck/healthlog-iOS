import Foundation

/// **The token lengths `POST /api/devices` accepts** (beta 328: a 256-digit
/// push-to-start token answered `422 "64 bis 200 Zeichen"`, and with it the
/// whole registration fell: push, relay and Live Activity).
///
/// The server checks the whole body at once, so one token outside its range
/// refuses everything else with it. A token outside the range is therefore
/// left out of the body and the rest goes out; the token is optional on the
/// server in every field. What was left out is reported by field and length,
/// never by value.
///
/// The ranges follow the server's OpenAPI document for `POST /api/devices`
/// (built from the same zod schemas the route parses with):
/// - `liveActivityStart.token`: `minLength: 64`, hex. The upper bound is a
///   plausibility bound of 512 (`APNS_TOKEN_MAX_HEX`, server 1.49.1), not
///   the 200 of 1.49.0/1.50: push-to-start tokens already run to 256, and
///   from 1.49.1 the server leaves an optional token it cannot take out of
///   the registration and names it instead of refusing the body. A server
///   up to 1.49.0 refuses the whole body with 422; the registration then
///   goes once more without any Live Activity token, so push and relay
///   still register (`NotificationService.withoutLiveActivityTokens`).
/// - `liveActivityPushToken` and `liveActivityTokens[].token`: `minLength: 8`,
///   `maxLength: 256`, hex (`src/app/api/devices/route.ts`).
/// - `apnsToken`: also 8 to 256. It is the registration itself, so it is
///   never dropped; Apple's device tokens are 64 or 160 hex digits.
///
/// The app does not read the OpenAPI document at run time; the numbers are
/// copied from it, and a server that changes them changes them there first.
public enum DeviceTokenBounds {
    /// `liveActivityStart.token` (the push-to-start token): the real token
    /// always goes; only one past 512 hex digits is nonsense and stays out.
    public static let pushToStart = 64 ... 512
    /// `liveActivityPushToken` and each `liveActivityTokens[].token`.
    public static let liveActivityUpdate = 8 ... 256

    /// One token the body left out.
    public struct Dropped: Equatable, Sendable {
        /// The wire field, e.g. `liveActivityStart.token`.
        public let field: String
        /// The token's length, never its value.
        public let length: Int
        public let allowed: ClosedRange<Int>
    }

    /// `token` when its length is inside `range`, else `nil` with the drop noted.
    static func kept(_ token: String?, field: String, range: ClosedRange<Int>, dropped: inout [Dropped]) -> String? {
        guard let token else { return nil }
        guard range.contains(token.count) else {
            dropped.append(Dropped(field: field, length: token.count, allowed: range))
            return nil
        }
        return token
    }

    /// The direct Live Activity token, inside its range or left out.
    public static func bounded(liveActivityPushToken token: String?, dropped: inout [Dropped]) -> String? {
        kept(token, field: "liveActivityPushToken", range: liveActivityUpdate, dropped: &dropped)
    }

    /// The per-Activity list without the entries whose token lies outside
    /// its range. `nil` stays `nil` (the capability is shut).
    public static func bounded(liveActivityTokens tokens: [LiveActivityTokenWire]?, dropped: inout [Dropped]) -> [LiveActivityTokenWire]? {
        tokens?.filter { kept($0.token, field: "liveActivityTokens[].token", range: liveActivityUpdate, dropped: &dropped) != nil }
    }

    /// The device's own fields with the push-to-start statement left out when
    /// its token lies outside 64...512, and the relay-started Activities
    /// whose token lies outside 8...256. A withdrawal (`liveActivityStart:
    /// null`) carries no token and always goes.
    public static func bounded(_ fields: DeviceRegistrationPushFields, dropped: inout [Dropped]) -> DeviceRegistrationPushFields {
        var next = fields
        if case let .some(.some(start)) = fields.liveActivityStart,
           kept(start.token, field: "liveActivityStart.token", range: pushToStart, dropped: &dropped) == nil
        {
            next.liveActivityStart = nil
        }
        next.relayStartedActivities = fields.relayStartedActivities.filter {
            kept($0.token, field: "liveActivityTokens[].token", range: liveActivityUpdate, dropped: &dropped) != nil
        }
        return next
    }

    /// The fields with every Live Activity token left out: the one retry
    /// after a `422` on a body that carried one, so a limit this build does
    /// not know yet never keeps push and relay from registering.
    public static func withoutLiveActivityTokens(_ fields: DeviceRegistrationPushFields) -> DeviceRegistrationPushFields {
        var next = fields
        if case .some(.some) = fields.liveActivityStart { next.liveActivityStart = nil }
        next.relayStartedActivities = []
        return next
    }
}
