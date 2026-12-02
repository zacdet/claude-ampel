/// Dotted release versions such as "1.0.1" or the tag "v1.0.1".
public enum AppVersion {
    /// Numeric parts, or nil if the string is not a plain dotted version.
    public static func parts(_ version: String) -> [Int]? {
        let trimmed = version.hasPrefix("v") ? version.dropFirst() : Substring(version)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        return parts.map { $0! }
    }

    /// `candidate` is a strictly higher version than `current` ("1.0" == "1.0.0").
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = parts(candidate), let b = parts(current) else { return false }
        let n = max(a.count, b.count)
        let pad = { (p: [Int]) in p + Array(repeating: 0, count: n - p.count) }
        return pad(b).lexicographicallyPrecedes(pad(a))
    }
}
