import Foundation

public struct LocalModel: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var model: String

    public init(id: String = UUID().uuidString, name: String, baseURL: String, model: String) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.model = model
    }

    public var isRemote: Bool { id == LocalModels.remoteID }
    public var base: URL? { URL(string: baseURL) }
}

public enum LocalModels {
    public static let listKey = "darvis.localModels"
    public static let selectedKey = "darvis.localModel.selected"
    public static let remoteID = "remote-ds4"

    public static var unavailable: LocalModel { LocalModel(id: remoteID, name: "DS4", baseURL: "", model: "deepseek-chat") }

    public static func remote(_ machines: [Machine] = MachineRegistry.load()) -> LocalModel? {
        MachineRegistry.machine(for: .localModel, in: machines).map {
            LocalModel(id: remoteID, name: "\($0.name) DS4", baseURL: "", model: "deepseek-chat")
        }
    }
    @TaskLocal public static var pinned: LocalModel?

    public static func all(_ defaults: UserDefaults = .standard, guest: Bool = DarvisProfile.isGuest) -> [LocalModel] {
        (guest ? [] : remote(MachineRegistry.load(defaults)).map { [$0] } ?? []) + added(defaults)
    }

    public static func added(_ defaults: UserDefaults = .standard) -> [LocalModel] {
        guard let data = defaults.data(forKey: listKey), let list = try? JSONDecoder().decode([LocalModel].self, from: data) else { return [] }
        return list.filter { !$0.isRemote && $0.base != nil }
    }

    public static func selected(_ defaults: UserDefaults = .standard, guest: Bool = DarvisProfile.isGuest) -> LocalModel? {
        let list = all(defaults, guest: guest)
        let id = defaults.string(forKey: selectedKey)
        return list.first { $0.id == id } ?? list.first
    }

    public static func save(_ model: LocalModel, to defaults: UserDefaults = .standard) {
        var list = added(defaults).filter { $0.id != model.id }
        list.append(model)
        write(list, defaults)
        defaults.set(model.id, forKey: selectedKey)
    }

    public static func remove(_ id: String, from defaults: UserDefaults = .standard) {
        write(added(defaults).filter { $0.id != id }, defaults)
        if defaults.string(forKey: selectedKey) == id { defaults.removeObject(forKey: selectedKey) }
    }

    private static func write(_ list: [LocalModel], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: listKey) }
    }

    public static func normalizedBase(_ text: String) -> URL? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(" ") else { return nil }
        if !raw.contains("://") { raw = "http://" + raw }
        guard var components = URLComponents(string: raw), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        components.query = nil; components.fragment = nil
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/chat/completions", "/models"] where path.hasSuffix(suffix) { path.removeLast(suffix.count) }
        if path.isEmpty { path = "/v1" }
        components.path = path
        return components.url
    }

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    public static let urlSession: Transport = { try await URLSession.shared.data(for: $0) }

    public static func models(at base: URL, transport: Transport = urlSession) async throws -> [String] {
        var request = URLRequest(url: base.appendingPathComponent("models"))
        request.timeoutInterval = 5
        let (data, response) = try await transport(request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LocalModelFailure.response }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else { throw LocalModelFailure.format }
        return list.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
    }
}

public enum LocalModelFailure: Error, LocalizedError {
    case response, format

    public var errorDescription: String? {
        switch self {
        case .response: "서버가 모델 목록을 주지 않았어요. 주소와 서버가 켜져 있는지 확인해 주세요."
        case .format: "OpenAI 호환 서버의 답이 아니에요. 주소 끝이 /v1인지 확인해 주세요."
        }
    }
}
