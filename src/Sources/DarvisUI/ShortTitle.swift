package enum ShortTitle {
    package static func text(_ title: String, limit: Int) -> String {
        let flat = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}
