#if os(macOS)
import Foundation
import Darwin
import AmbientContextKit

package enum ChromeAmbient {
    package static let helperID = "app.darvis.chrome-bridge"
    package static let askTimeout: TimeInterval = 0.1
    package static let operation = "ambientCurrent"
    static let nodeLimit = 203, textLimit = 20_000, titleLimit = 300, urlLimit = 2_048, depthLimit = 32

    package static func parentTarget(environment: [String: String] = ProcessInfo.processInfo.environment)
        -> (target: AmbientProvider.HelperTarget, name: String)? {
        let parent = getppid()
        guard parent > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(parent, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        if let range = path.range(of: ".app/Contents/MacOS/", options: .backwards) {
            let bundle = Bundle(path: String(path[..<range.lowerBound]) + ".app")
            guard let id = bundle?.bundleIdentifier, !id.isEmpty else { return nil }
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String ?? id
            return (AmbientProvider.HelperTarget(id: id, pid: parent), name)
        }
        guard let id = environment["DARVIS_AMBIENT_FOR_ID"], id.range(of: #"^[A-Za-z0-9.-]{1,128}$"#, options: .regularExpression) != nil else { return nil }
        return (AmbientProvider.HelperTarget(id: id, pid: parent), id)
    }

    package static func folder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        environment["DARVIS_AMBIENT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? AmbientProvider.defaultFolder
    }

    package static func snapshot(reply: Data?, rootTitle: String) -> AmbientSnapshot {
        let attributes = ["via": "browser-extension"]
        guard let reply, let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let ambient = object["ambient"] as? [String: Any] else {
            return AmbientSnapshot(windows: [], rootTitle: rootTitle, rootAttributes: attributes)
        }
        var budget = nodeLimit
        let nodes = (ambient["nodes"] as? [Any] ?? []).compactMap { node($0, depth: 0, budget: &budget) }
        let display = ambient["display"] as? [String: Any]
        let open = (ambient["sensitive"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } ?? false
        return AmbientSnapshot(windows: nodes, displayTitle: (display?["title"] as? String).map { String($0.prefix(80)) },
                               displayDetail: (display?["detail"] as? String).map { String($0.prefix(80)) },
                               sensitive: !open, rootTitle: rootTitle, rootAttributes: attributes)
    }

    private static func node(_ value: Any, depth: Int, budget: inout Int) -> AmbientNode? {
        guard depth <= depthLimit, budget > 0, let object = value as? [String: Any], let id = object["id"] as? String,
              AmbientNode.validID(id) else { return nil }
        budget -= 1
        let role = (object["role"] as? String).flatMap(AmbientNode.Role.init(rawValue:)) ?? .group
        var children: [AmbientNode] = []
        for child in object["children"] as? [Any] ?? [] {
            guard budget > 0 else { break }
            if let built = node(child, depth: depth + 1, budget: &budget) { children.append(built) }
        }
        let flag = { (key: String) in (object[key] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false }
        return AmbientNode(id: id, role: role, title: (object["title"] as? String).map { String($0.prefix(titleLimit)) },
                           text: (object["text"] as? String).map { String($0.prefix(textLimit)) },
                           url: (object["url"] as? String).map { String($0.prefix(urlLimit)) },
                           selected: flag("selected"), focused: flag("focused"), children: children)
    }

    package static func provider(ask: @escaping @Sendable () async -> Data?) -> AmbientProvider? {
        guard let (target, name) = parentTarget() else { return nil }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        return AmbientProvider(appID: helperID, appName: "Darvis Chrome bridge", appVersion: version, folder: folder(),
                               helperFor: target) {
            snapshot(reply: await ask(), rootTitle: name)
        }
    }
}
#endif
