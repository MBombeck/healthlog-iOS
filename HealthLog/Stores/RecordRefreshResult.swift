/// What the read of one record came to. A detail page asks for its record
/// itself: the list it may have come from can be older than the record, or not
/// read at all (a search hit, a related row). ``RecordUnreadState`` shows it.
public enum RecordRefreshResult: Equatable, Sendable {
    case read
    /// The server has no such record; it has left the list.
    case gone
    /// Nothing is known about the record; it can be asked again.
    case failed
}
