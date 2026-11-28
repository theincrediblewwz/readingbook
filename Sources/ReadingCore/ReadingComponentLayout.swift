import Foundation

/// One previous display configuration, not a copy of book knowledge. A full
/// declaration is retained only when parts/bindings or the title change.
public struct CompositionLayoutBackup: Codable, Hashable, Sendable {
    public var rootID: String
    public var layout: [CompositionLayoutNode]
    public var bindingsRevision: String
    public var markerAssets: [String: [String: String]]? = nil
    public var markerOverrides: [String: SpatialMarkerOverrides]? = nil
    public var composition: CompositionDefinition? = nil
    public var title: String? = nil
}
public enum ReadingComponentLayout {
    public static func revision(_ definition: CompositionDefinition) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try BookImporter.sha256(encoder.encode(definition))
    }
    public static func revision(_ view: ViewDefinition) throws -> String {
        var current = view; current.previousLayout = nil
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try BookImporter.sha256(encoder.encode(current))
    }
    private static func bindingsRevision(_ definition: CompositionDefinition) throws -> String {
        var value = definition; value.layout = []; value.rootID = ""
        for index in value.parts.indices { value.parts[index].markerAssets = nil; value.parts[index].markerOverrides = nil }
        return try revision(value)
    }
    fileprivate static func staleRevision(_ view: ViewDefinition, current: String, patch: ReadingComponentPatch? = nil,
                                          reads requiredReads: [[String: Any]]? = nil) -> ReadingToolArgumentError {
        let reads = requiredReads ?? patch?.refreshReads(viewID: view.id) ?? [["viewID": view.id]]
        return ReadingToolArgumentError(issues: [["kind": "component_revision", "pathBase": "tool_arguments", "path": "/layoutRevision",
            "currentRevision": current, "refreshReads": reads,
            "reason": "工作台已更新，仍有需要核对的目标。用components_list按refreshReads只读取所列区段，核对后沿用草稿，更新版本和确需调整的字段。"]], rawArguments: nil)
    }

    fileprivate static func checkedPatchRevision(_ expected: String, patch: ReadingComponentPatch, protection: ReadingComponentEditProtection,
                                                  current: ViewDefinition, types: [EntityType], allowsRebase: Bool) throws -> String {
        let latest = try revision(current)
        let stale = expected != latest
        let conflicts = protection.issues(for: patch, current: current, types: types)
        guard stale || !conflicts.isEmpty else { return expected }
        let repair = patch.removingConflicts(conflicts)
        let base = stale && allowsRebase ? try protection.observedBase(expected) : nil
        let reads = base.flatMap { baseline in
            repair.patch.map { protection.stalePatchReads($0, base: baseline, current: current) }
        }
        if conflicts.isEmpty, reads?.isEmpty == true { return latest }
        var feedback = Array(conflicts.prefix(24))
        if !feedback.isEmpty {
            let canReuse = !stale || reads?.isEmpty == true
            var plan: [String: Any] = ["remainingFieldCount": repair.fieldCount, "reuseDraftRevision": canReuse,
                "conflictCount": conflicts.count]
            if repair.fieldCount > 0 && (1...32).contains(repair.edits.count) { plan["suggestedEdits"] = repair.edits }
            feedback[0]["patchRepair"] = plan
        }
        if stale, (repair.patch != nil || feedback.isEmpty), reads?.isEmpty != true {
            feedback = staleRevision(current, current: latest, patch: repair.patch, reads: reads).issues + feedback
        }
        throw ReadingToolArgumentError(issues: feedback, rawArguments: nil)
    }

    fileprivate static func checkedCardRevision(_ expected: String, edits: ReadingCompositionEdits,
                                                 protection: ReadingComponentEditProtection, current: ViewDefinition,
                                                 definition: CompositionDefinition, types: [EntityType]) throws -> String {
        let latest = try revision(current)
        let stale = expected != latest
        let conflicts = protection.issues(for: edits, current: current, types: types)
        guard stale || !conflicts.isEmpty else { return latest }
        let repair = edits.removingCardConflicts(conflicts)
        let base = stale ? try protection.observedBase(expected) : nil
        let reads = base.flatMap { baseline in
            repair.remaining.map { protection.staleCardReads($0, base: baseline, current: current) }
        }
        if conflicts.isEmpty, reads?.isEmpty == true { return latest }
        var feedback = Array(conflicts.prefix(24))
        if !feedback.isEmpty {
            var plan: [String: Any] = ["remainingFieldCount": repair.fieldCount, "reuseDraftRevision": !stale || reads?.isEmpty == true,
                                       "conflictCount": conflicts.count]
            if repair.fieldCount > 0 && (1...32).contains(repair.edits.count) { plan["suggestedEdits"] = repair.edits }
            feedback[0]["patchRepair"] = plan
        }
        if stale, (repair.remaining != nil || feedback.isEmpty), reads?.isEmpty != true {
            let targets = reads ?? (repair.remaining ?? edits).refreshReads(viewID: current.id, in: definition)
            feedback = staleRevision(current, current: latest, reads: targets).issues + feedback
        }
        throw ReadingToolArgumentError(issues: feedback, rawArguments: nil)
    }

    public static func changed(_ view: ViewDefinition, expectedRevision: String, layout: [CompositionLayoutNode]?,
                               rootID: String?, restore: Bool, markerAssets: [String: [String: String]]? = nil, markerOverrides: [String: SpatialMarkerOverrides]? = nil,
                               composition replacement: CompositionDefinition? = nil, title: String? = nil,
                               patch: ReadingComponentPatch? = nil, in book: BookProject) throws -> ViewDefinition {
        guard view.rendererID == "reading.composition", view.configuration?["presentation"] != "inline", let current = view.composition else {
            throw ReadingError.invalid("只能完善已有的独立组合工作台，原书与分析资料不会改变。")
        }
        // Old geometry-only callers may still use a composition hash. A
        // structural/title update must include the whole current view identity.
        let structural = replacement != nil || patch != nil || (restore && view.previousLayout?.composition != nil)
        let currentRevision = try revision(view)
        let legacyRevision = structural ? nil : try revision(current)
        guard expectedRevision == currentRevision || expectedRevision == legacyRevision else {
            throw staleRevision(view, current: currentRevision, patch: patch)
        }
        let bindings = try bindingsRevision(current)
        var composition = current, nextTitle = view.title
        if restore {
            guard replacement == nil, patch == nil, title == nil, layout == nil, rootID == nil, markerAssets == nil, markerOverrides == nil,
                  let backup = view.previousLayout, backup.bindingsRevision == bindings else {
                throw ReadingError.invalid("没有可恢复的同一份资料布局；未改动当前视图。")
            }
            if let prior = backup.composition { composition = prior; nextTitle = backup.title ?? view.title }
            else {
                composition.layout = backup.layout; composition.rootID = backup.rootID
                for index in composition.parts.indices { composition.parts[index].markerAssets = backup.markerAssets?[composition.parts[index].id]; composition.parts[index].markerOverrides = backup.markerOverrides?[composition.parts[index].id] }
            }
        } else if let replacement {
            guard layout == nil, patch == nil, rootID == nil, markerAssets == nil, markerOverrides == nil else {
                throw ReadingError.invalid("原位完善传完整composition；不要再混入layout或素材补丁。")
            }
            composition = replacement; nextTitle = title ?? view.title
        } else {
            guard title == nil else { throw ReadingError.invalid("工作台改名需与完整composition及最新版本一起提交。") }
            guard layout != nil || patch != nil || markerAssets != nil || markerOverrides != nil, rootID == nil || layout != nil else {
                throw ReadingError.invalid("请提供布局、已有元件绑定或地图素材设置。")
            }
            if let patch {
                guard layout == nil else { throw ReadingError.invalid("局部编辑或完整布局只能选一种。") }
                composition = try patch.applying(to: current)
            }
            if let layout {
                guard !layout.isEmpty, layout.count <= 48 else { throw ReadingError.invalid("请提供完整的1至48项布局。") }
                composition.layout = layout; composition.rootID = rootID ?? composition.rootID
            }
            if let markerAssets {
                let mapIDs = Set(composition.parts.filter { $0.primitive == .map }.map(\.id))
                guard !markerAssets.isEmpty, markerAssets.count <= 24, Set(markerAssets.keys).isSubset(of: mapIDs) else { throw ReadingError.invalid("markerAssets只能引用本视图已有geo.map元件ID。") }
                for index in composition.parts.indices {
                    if let values = markerAssets[composition.parts[index].id] {
                        composition.parts[index].markerAssets = values.isEmpty ? [:]
                            : (composition.parts[index].markerAssets ?? [:]).merging(values) { _, new in new }
                    }
                }
            }
            if let markerOverrides {
                let mapIDs = Set(composition.parts.filter { $0.primitive == .map }.map(\.id))
                guard !markerOverrides.isEmpty, markerOverrides.count <= 24, Set(markerOverrides.keys).isSubset(of: mapIDs) else { throw ReadingError.invalid("markerOverrides只能引用本视图已有geo.map元件ID。") }
                for index in composition.parts.indices {
                    if let patch = markerOverrides[composition.parts[index].id] {
                        try patch.validate(); try patch.validateReferences(in: book)
                        composition.parts[index].markerOverrides = (composition.parts[index].markerOverrides ?? .init()).merging(patch)
                    }
                }
            }
        }
        guard !nextTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, nextTitle.utf8.count <= 400 else { throw ReadingError.invalid("工作台名称无效。") }
        do { try CompositionRuntime.validate(composition, in: book) }
        catch let error as ReadingCompositionError {
            if let patch { throw patch.remap(error, prior: current) }
            throw error
        }
        var previous = CompositionLayoutBackup(rootID: current.rootID, layout: current.layout,
                                               bindingsRevision: try bindingsRevision(composition))
        if previous.bindingsRevision != bindings || nextTitle != view.title {
            previous.layout = []; previous.composition = current; previous.title = view.title
        } else {
            let materials = Dictionary(uniqueKeysWithValues: current.parts.compactMap { part in part.markerAssets.map { (part.id, $0) } })
            previous.markerAssets = materials.isEmpty ? nil : materials
            let overrides = Dictionary(uniqueKeysWithValues: current.parts.compactMap { part in part.markerOverrides.map { (part.id, $0) } })
            previous.markerOverrides = overrides.isEmpty ? nil : overrides
        }
        guard try JSONEncoder().encode(previous).count <= 32_768 else { throw ReadingError.invalid("上次布局超过可恢复大小，未覆盖。") }
        var updated = view
        if updated.composition != composition || updated.title != nextTitle { updated.previousLayout = previous; updated.composition = composition; updated.title = nextTitle }
        return updated
    }
}
extension LibraryRepository {
    /// Re-read current canonical data in one actor turn. Concurrent notes,
    /// analyses and other view edits are retained rather than copied from chat.
    public func updateReadingComponentLayout(bookID: String, sourceHash: String, viewID: String, expectedRevision: String,
                                             layout: [CompositionLayoutNode]?, rootID: String? = nil, restore: Bool = false, markerAssets: [String: [String: String]]? = nil, markerOverrides: [String: SpatialMarkerOverrides]? = nil,
                                             composition: CompositionDefinition? = nil, title: String? = nil, progressUpdate: ReadingTimelineProgressUpdate? = nil,
                                             grant: ControlledWriteGrant? = nil, patch: ReadingComponentPatch? = nil,
                                             editProtection: ReadingComponentEditProtection? = nil,
                                             compositionEdits: ReadingCompositionEdits? = nil) throws -> ReadingComponentInstallation {
        try Task.checkCancellation()
        let directory = try bookDirectory(bookID, mustExist: true)
        try recoverDocument(in: directory)
        var current = try readProject(in: directory)
        guard current.sourceHash == sourceHash, let index = current.views.firstIndex(where: { $0.id == viewID }),
              !PluginEngine.disabledViewIDs(in: current).contains(viewID) else {
            throw ReadingError.invalid("原书版本或组件可用状态已改变，未调整布局。")
        }
        let before = current
        let existing = current.views[index]
        var revisionForWrite = expectedRevision
        var checkedCardFields = false
        if let patch, let editProtection {
            let purePatch = layout == nil && rootID == nil && !restore && markerAssets == nil && markerOverrides == nil
                && composition == nil && title == nil && progressUpdate == nil && patch.argumentIssues.isEmpty
            revisionForWrite = try ReadingComponentLayout.checkedPatchRevision(expectedRevision, patch: patch, protection: editProtection,
                current: existing, types: current.types, allowsRebase: purePatch)
        }
        let replacement: CompositionDefinition?
        if let compositionEdits {
            guard let saved = existing.composition, composition == nil, progressUpdate == nil, patch == nil,
                  layout == nil, rootID == nil, !restore, markerAssets == nil, markerOverrides == nil else {
                throw ReadingError.invalid("局部组合编辑须用于已有工作台，并单独提交修改字段。")
            }
            let issues = compositionEdits.argumentIssues
            guard issues.isEmpty else { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil) }
            if let editProtection, compositionEdits.isCardEdit, title == nil {
                revisionForWrite = try ReadingComponentLayout.checkedCardRevision(expectedRevision, edits: compositionEdits,
                    protection: editProtection, current: existing, definition: saved, types: current.types)
                checkedCardFields = true
            } else {
                let latest = try ReadingComponentLayout.revision(existing)
                guard expectedRevision == latest else {
                    throw ReadingComponentLayout.staleRevision(existing, current: latest, reads: compositionEdits.refreshReads(viewID: viewID, in: saved))
                }
            }
            replacement = try compositionEdits.applying(to: saved)
        } else if let progressUpdate {
            let currentRevision = try ReadingComponentLayout.revision(existing)
            guard expectedRevision == currentRevision else {
                throw ReadingComponentLayout.staleRevision(existing, current: currentRevision)
            }
            replacement = try progressUpdate.applying(to: existing, in: current)
        } else { replacement = composition }
        let view: ViewDefinition
        do {
            view = try ReadingComponentLayout.changed(existing, expectedRevision: revisionForWrite, layout: layout, rootID: rootID, restore: restore,
                markerAssets: markerAssets, markerOverrides: markerOverrides, composition: replacement, title: title, patch: patch, in: current)
        } catch let error as ReadingCompositionError {
            if let compositionEdits, let replacement {
                throw compositionEdits.remap(error, definition: replacement, prior: existing.composition, types: current.types)
            }
            throw error
        }
        if patch == nil, !checkedCardFields, let editProtection {
            let argument = restore ? "restoreLayout" : progressUpdate != nil ? "progressGroups" : replacement != nil ? "composition" : "layout"
            var conflicts = editProtection.issues(replacing: existing, with: view, argument: argument, types: current.types)
            if let compositionEdits, let replacement {
                conflicts = conflicts.map { issue in
                    var row = issue
                    let path = (issue["path"] as? String ?? "").split(separator: "/")
                    if path.count >= 2, let target = issue["targetID"] as? String,
                       let revised = compositionEdits.argumentPath(section: String(path[1]), id: target, in: replacement) {
                        row["path"] = revised
                    } else { row["pathBase"] = "saved_composition" }
                    return row
                }
            }
            if !conflicts.isEmpty { throw ReadingToolArgumentError(issues: conflicts, rawArguments: nil) }
        }
        let continued = editProtection?.accepting(prior: existing, saved: view)
        guard view != current.views[index] else {
            return .init(project: current, view: view, created: false, priorComposition: (patch != nil || compositionEdits != nil) ? existing.composition : nil, editProtection: continued,
                         patchRebased: revisionForWrite != expectedRevision)
        }
        current.views[index] = view
        try Task.checkCancellation()
        let saved = try saveCanonicalProject(current)
        try followOwnComponentAppend(grant: grant, before: before, after: saved)
        return .init(project: saved, view: view, created: false, priorComposition: (patch != nil || compositionEdits != nil) ? existing.composition : nil,
                     editProtection: continued, patchRebased: revisionForWrite != expectedRevision)
    }

    /// Directory pages must use the same current definition read by the
    /// version-checked writer, even when the mounted window is still updating.
    public func readReadingComponentView(bookID: String, sourceHash: String, viewID: String) throws -> ViewDefinition? {
        try readCurrentComponent(bookID: bookID, sourceHash: sourceHash, viewID: viewID)?.view
    }

    public func readReadingComponentDirectory(bookID: String, sourceHash: String, request: ReadingComponentDirectoryRequest,
                                              reuseWithin snapshot: ReadingQuerySnapshot?, includeRelations: Bool = false) throws -> (view: ViewDefinition, data: Data)? {
        guard let id = request.viewID,
              let current = try readCurrentComponent(bookID: bookID, sourceHash: sourceHash, viewID: id) else { return nil }
        guard current.view.rendererID == "reading.composition" else { return (current.view, Data()) }
        var page = try ReadingComponentDeclaration.page(current.view, request: request, types: current.project.types)
        if let snapshot {
            if request.section == nil, includeRelations {
                try ReadingComponentDeclaration.addScopedRelationBindings(to: &page, view: current.view, project: current.project, snapshot: snapshot)
            }
            if request.section == nil || request.section == "sources" {
                try ReadingComponentDeclaration.addTableSourceOptions(to: &page, view: current.view, project: current.project, snapshot: snapshot)
            }
        }
        return (current.view, try JSONSerialization.data(withJSONObject: page, options: [.sortedKeys]))
    }

    private func readCurrentComponent(bookID: String, sourceHash: String, viewID: String) throws -> (view: ViewDefinition, project: BookProject)? {
        try Task.checkCancellation()
        let directory = try bookDirectory(bookID, mustExist: true)
        try recoverDocument(in: directory)
        let current = try readProject(in: directory)
        guard current.sourceHash == sourceHash, !PluginEngine.disabledViewIDs(in: current).contains(viewID),
              let view = current.views.first(where: { $0.id == viewID && $0.configuration?["presentation"] != "inline" }) else { return nil }
        return (view, current)
    }
}
