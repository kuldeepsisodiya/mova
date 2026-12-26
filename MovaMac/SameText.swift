import Foundation

/// Tells whether two readings are the same text. Text recognition reads a line slightly
/// differently from frame to frame ("today" / "todav"), and that isn't new text.
nonisolated enum SameText {
    static func matches(_ a: String, _ b: String) -> Bool {
        let first = Array(ScreenChangeTracker.normalize(a)), second = Array(ScreenChangeTracker.normalize(b))
        if first == second { return true }
        let longest = max(first.count, second.count)
        // One letter in twelve may differ. Short texts must match exactly: "on" isn't "off".
        let allowed = longest / 12
        guard allowed > 0, abs(first.count - second.count) <= allowed else { return false }
        // A different number is different text: a score, a price, a level.
        guard first.filter(\.isNumber) == second.filter(\.isNumber) else { return false }
        return distance(first, second, limit: allowed) <= allowed
    }

    /// Edit distance, giving up once it's over `limit`.
    private static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            var best = row[0]
            for j in b.indices {
                let next = min(row[j + 1] + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = row[j + 1]
                row[j + 1] = next
                best = min(best, next)
            }
            if best > limit { return best }
        }
        return row[b.count]
    }
}
