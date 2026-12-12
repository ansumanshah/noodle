extension [String] {
    /// The element right after `flag` in an argv list, nil when the flag is absent or last.
    func argument(after flag: String) -> String? {
        guard let index = firstIndex(of: flag), index + 1 < count else { return nil }
        return self[index + 1]
    }
}
