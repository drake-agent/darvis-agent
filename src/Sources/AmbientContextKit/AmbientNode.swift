import Foundation
import CoreGraphics

public struct AmbientNode: Sendable, Equatable {
    public enum Role: String, Sendable {
        case application = "Application", window = "Window", group = "Group", list = "List", table = "Table", row = "Row"
        case cell = "Cell", text = "Text", heading = "Heading", link = "Link", image = "Image", page = "Page", document = "Document"
    }

    public var id: String
    public var role: Role
    public var subrole: String?
    public var title: String?
    public var text: String?
    public var url: String?
    public var selected = false
    public var focused = false
    public var visible: Bool?
    public var attributes: [String: String] = [:]
    public var children: [AmbientNode] = []

    public init(id: String, role: Role, subrole: String? = nil, title: String? = nil, text: String? = nil, url: String? = nil,
                selected: Bool = false, focused: Bool = false, visible: Bool? = nil, attributes: [String: String] = [:],
                children: [AmbientNode] = []) {
        self.id = id; self.role = role; self.subrole = subrole; self.title = title; self.text = text; self.url = url
        self.selected = selected; self.focused = focused; self.visible = visible; self.attributes = attributes; self.children = children
    }

    public static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }

    func json(seen: inout Set<String>) -> [String: Any]? {
        guard Self.validID(id), seen.insert(id).inserted else { return nil }
        var object: [String: Any] = ["id": id, "role": role.rawValue]
        if let subrole { object["subrole"] = subrole }
        if let title { object["title"] = title }
        if let text { object["content"] = [["type": "text", "text": text]] }
        if let url { object["url"] = url }
        if selected { object["selected"] = true }
        if focused { object["focused"] = true }
        if let visible { object["visible"] = visible }
        if !attributes.isEmpty { object["attributes"] = attributes }
        let kids = children.compactMap { $0.json(seen: &seen) }
        if !kids.isEmpty { object["children"] = kids }
        return object
    }
}

public struct AmbientSnapshot: Sendable, Equatable {
    public var windows: [AmbientNode]
    public var displayTitle: String?
    public var displayDetail: String?
    public var sensitive: Bool
    public var rootTitle: String?
    public var rootAttributes: [String: String]

    public init(windows: [AmbientNode], displayTitle: String? = nil, displayDetail: String? = nil, sensitive: Bool = false,
                rootTitle: String? = nil, rootAttributes: [String: String] = [:]) {
        self.windows = windows; self.displayTitle = displayTitle; self.displayDetail = displayDetail; self.sensitive = sensitive
        self.rootTitle = rootTitle; self.rootAttributes = rootAttributes
    }
}

public struct AmbientLocation: Sendable, Equatable {
    public enum State: String, Sendable { case visible, offscreen, gone }
    public var state: State
    public var rects: [CGRect]
    public var windowNumber: Int?

    public init(state: State, rects: [CGRect] = [], windowNumber: Int? = nil) {
        self.state = state; self.rects = rects; self.windowNumber = windowNumber
    }

    func json(id: String) -> [String: Any] {
        var object: [String: Any] = ["id": id, "state": state.rawValue]
        if state != .gone {
            object["rects"] = rects.map { ["x": Double($0.origin.x), "y": Double($0.origin.y), "w": Double($0.width), "h": Double($0.height)] }
            if let windowNumber { object["window"] = windowNumber }
        }
        return object
    }
}
