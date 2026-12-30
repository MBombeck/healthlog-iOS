import Foundation

/// **Which server row an entry logged offline became.**
///
/// The outbox sends such an entry later and nobody hears the id it got, so the
/// next read of the server's list has to find it. Each entry takes at most one
/// row and each row at most one entry: two equal entries stay two.
enum OfflineEntryMatch {
    struct Pair: Equatable, Sendable {
        let local: Int
        let remote: Int
    }

    static func pairs<Local, Remote>(
        _ locals: [Local],
        _ remotes: [Remote],
        isSame: (Local, Remote) -> Bool
    ) -> [Pair] {
        var open = Array(remotes.indices)
        return locals.indices.compactMap { index in
            guard let position = open.firstIndex(where: { isSame(locals[index], remotes[$0]) }) else { return nil }
            return Pair(local: index, remote: open.remove(at: position))
        }
    }
}
