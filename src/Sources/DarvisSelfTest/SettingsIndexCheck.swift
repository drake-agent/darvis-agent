import Foundation

func settingsIndexCheck() throws {
    let mac = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../DarvisMac").standardized
    let sidebar = try String(contentsOf: mac.appendingPathComponent("SettingsSidebar.swift"), encoding: .utf8)
    let registry = try String(contentsOf: mac.appendingPathComponent("VoiceSettings.swift"), encoding: .utf8)

    guard let start = sidebar.range(of: "static let all: [SettingsIndexEntry] = {\n"),
          let end = sidebar.range(of: "\n        return entries\n", range: start.upperBound..<sidebar.endIndex) else {
        throw CheckError.failed("SettingsIndexEntry.all not found in SettingsSidebar.swift")
    }
    let rows = sidebar[start.upperBound..<end.lowerBound].split(separator: "\n").map(String.init)
        .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix(".init(") }
    var indexed: Set<String> = []
    for row in rows {
        if row.hasSuffix(", .pageOnly),") { continue }
        guard let open = row.range(of: ", .setting(", options: .backwards), row.hasSuffix(")),") else {
            throw CheckError.failed("index row names neither .setting(...) nor .pageOnly: \(row)")
        }
        let ids = matches(of: #""([a-z0-9_]+)""#, in: String(row[open.upperBound...]))
        try require(!ids.isEmpty, "index row .setting() with no id: \(row)")
        indexed.formUnion(ids)
    }
    try require(rows.count > 60, "SettingsIndexEntry.all parse found only \(rows.count) rows")

    guard let specsStart = registry.range(of: "static func specs(guest: Bool, keys: Keys) -> [SettingSpec] {"),
          let specsEnd = registry.range(of: "\n        return specs\n", range: specsStart.upperBound..<registry.endIndex) else {
        throw CheckError.failed("VoiceSettings.specs not found in VoiceSettings.swift")
    }
    let body = String(registry[specsStart.upperBound..<specsEnd.lowerBound])
    let registered = Set(matches(of: #"(?:toggle|choice|locked|voice)\("([a-z0-9_]+)""#, in: body)
        + matches(of: #"SettingSpec\(id: "([a-z0-9_]+)""#, in: body)
        + matches(of: #"\("([a-z0-9_]+)", "[^"]*", DarvisNotchLookTiles"#, in: body))
    try require(registered.count > 40, "VoiceSettings.specs parse found only \(registered.count) settings")

    let unknown = indexed.subtracting(registered).sorted(), unindexed = registered.subtracting(indexed).sorted()
    try require(unknown.isEmpty, "index rows name settings the registry does not have: \(unknown)")
    try require(unindexed.isEmpty, "registry settings with no index row: \(unindexed)")
    print("SETTINGS_INDEX_OK: \(rows.count) rows, \(registered.count) registry settings, each setting has a row")
}

private func matches(of pattern: String, in text: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
}
