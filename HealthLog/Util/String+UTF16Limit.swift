import Foundation

extension String {
    /// The text cut to at most `limit` UTF-16 units, the unit the server
    /// counts in, and never inside a character: one emoji can be eleven units.
    func limited(toUTF16 limit: Int) -> String {
        guard utf16.count > limit else { return self }
        var end = startIndex
        var units = 0
        for index in indices {
            units += self[index].utf16.count
            guard units <= limit else { break }
            end = self.index(after: index)
        }
        return String(self[..<end])
    }
}
