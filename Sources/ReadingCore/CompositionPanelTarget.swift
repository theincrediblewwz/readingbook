import Foundation

/// Display navigation is independent of selecting a knowledge object. Resolves
/// only nodes reachable from the current saved root; never creates a layout.
public struct CompositionPanelTarget: Equatable, Sendable {
    public enum State: String, Sendable { case open, collapse, close }
    public let requestedID: String
    public let layoutID: String
    public let ownerID: String
    public let path: [String]
    public let tabSelections: [String: String]
    public let partIDs: Set<String>

    public static func request(_ arguments: [String: Any]) throws -> (String, State) {
        guard Set(arguments.keys) == ["panelID", "state"],
              let id = arguments["panelID"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let raw = arguments["state"] as? String, let state = State(rawValue: raw) else {
            throw ReadingError.invalid("panel_present只接收panelID和state；panelID为当前组合的元件或布局ID，state为open、collapse或close。选择数据对象请用view_focus。")
        }
        return (id, state)
    }

    public static func resolve(_ id: String, in definition: CompositionDefinition) throws -> Self {
        let nodes = Dictionary(definition.layout.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var paths: [[String]] = [], visits = 0
        func visit(_ key: String, path: [String]) {
            guard visits < 192, path.count < 48, !path.contains(key), let node = nodes[key] else { return }
            visits += 1
            let next = path + [key]
            if key == id || node.kind == .part && node.partID == id { paths.append(next) }
            for child in node.children { visit(child, path: next) }
        }
        visit(definition.rootID, path: [])
        guard visits < 192 else { throw ReadingError.invalid("当前布局路径超过可检查上限，未改变展示；请先核对组合结构。") }
        guard paths.count == 1, let path = paths.first, let target = path.last else {
            throw ReadingError.invalid(paths.isEmpty
                ? "当前组合没有这个面板或页签；panelID应使用已有partID或layoutID，不是对象ID。可按需读取当前组件定义。"
                : "此ID对应多个展示位置；请用唯一的layoutID指定面板，不猜测要切换的页签。")
        }
        var tabs = [String: String]()
        for index in path.indices.dropLast() where nodes[path[index]]?.kind == .tabs {
            tabs[path[index]] = path[index + 1]
        }
        let owner = definition.canvasMapPart != nil && path.count > 1 ? path[1] : target
        return Self(requestedID: id, layoutID: target, ownerID: owner, path: path,
                    tabSelections: tabs, partIDs: Set(definition.parts(inLayout: target).map(\.id)))
    }

    public func isSelected(in tabs: [String: String], definition: CompositionDefinition) -> Bool {
        tabSelections.allSatisfy { parent, child in
            (tabs[parent] ?? definition.layout.first(where: { $0.id == parent })?.children.first) == child
        }
    }
}
