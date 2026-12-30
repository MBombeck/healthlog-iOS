import Foundation

/// **The cycle in the phone's calendar (#287).** The server hands the
/// calendar address out to a signed-in browser only, so the app links to the
/// cycle settings there and keeps no switch of its own.
enum CycleCalendarPage {
    /// `<server>/cycle?tab=settings`, on the own record only: the page in the
    /// browser always shows the account that signed in there.
    static func url(server: URL?, access: AccountAccess) -> URL? {
        guard let server, access.active == nil, access.recordKind == .self else { return nil }
        return server.appending(path: "cycle").appending(queryItems: [URLQueryItem(name: "tab", value: "settings")])
    }
}
