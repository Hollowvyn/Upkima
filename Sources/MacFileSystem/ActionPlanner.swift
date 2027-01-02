import FileSafety
import Foundation
import RuleCore

extension Engine {
    static func project(_ actions: [RuleAction], for rule: Rule, file: Candidate, in folder: WatchedFolder,
                        root: URL, directory: Directory, protected: [String], reserved: inout Set<String>) -> Plan {
        let source = root.appending(component: file.name, directoryHint: .notDirectory)
        var name = file.name
        var parent = root
        var current: Directory? = directory
        var outputs: [ActionOutput] = []
        var problem: String?
        for (index, action) in actions.enumerated() {
            do {
                if action.kind == .rename {
                    guard !name.hasPrefix(action.value), safeName(action.value + name) else {
                        throw RuleError("This prefix is already present or would create an invalid filename.")
                    }
                    name = action.value + name
                } else {
                    parent.append(component: action.value, directoryHint: .isDirectory)
                    if let existing = current {
                        current = try existing.vacant(action.value) ? nil : existing.visibleChild(action.value, at: parent)
                    }
                }
                let url = parent.appending(component: name, directoryHint: .notDirectory)
                outputs.append(ActionOutput(kind: action.kind, url: url, parent: current?.identity))
                if let reason = ruleLocationProtectionReason(parent.path, userProtectedDirectories: protected)
                    ?? ApplicationPathProtection.reason(for: name)
                    ?? ApplicationPathProtection.userProtectionReason(for: url.path, userProtectedDirectories: protected) {
                    throw RuleError(reason)
                }
                guard try current?.vacant(name) != false, !reserved.contains(url.path.lowercased()) else {
                    throw RuleError("The name is taken or reserved in this preview.")
                }
            } catch {
                problem = "Action \(index + 1) · \(error.localizedDescription)"
                break
            }
        }
        if problem == nil { reserved.formUnion(outputs.map { $0.url.path.lowercased() }) }
        var plan = Plan(folderID: folder.id, ruleID: rule.id, ruleName: rule.name, source: source,
                        destination: outputs.first?.url ?? source, trash: false, externalDestination: nil,
                        root: directory.identity, original: file.original)
        plan.outputs = outputs
        plan.blockedReason = problem
        plan.renameInPlace = outputs.first?.kind == .rename
        plan.copyFile = outputs.first?.kind == .copy
        plan.destinationFolder = outputs.first?.parent
        return plan
    }
}
