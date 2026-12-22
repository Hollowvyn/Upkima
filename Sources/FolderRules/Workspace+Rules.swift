import Foundation
import RuleCore

extension Workspace {
    enum RuleChange: Equatable {
        case enabled(Bool), moveUp, moveDown, delete
    }

    func updateRule(_ rule: Rule, at index: Int, in folderID: UUID, change: RuleChange) {
        // A menu or confirmation can outlive the folder or row it opened on.
        guard sheet == nil, let folder, folder.id == folderID,
              folder.rules.indices.contains(index), folder.rules[index] == rule else { return }
        switch change {
        case .enabled(let value):
            guard rule.enabled != value, !value || rule.needsDestination != true else { return }
            changeRules { $0[index].enabled = value }
        case .moveUp, .moveDown:
            let target = index + (change == .moveUp ? -1 : 1)
            guard folder.rules.indices.contains(target) else { return }
            changeRules { $0.swapAt(index, target) }
        case .delete:
            changeRules { $0.remove(at: index) }
        }
    }

    func newRule() {
        guard !busy, sheet == nil, folder != nil else { return }
        destination = .folder
        sheet = .editor(nil)
    }

    func editRule(_ rule: Rule, in folderID: UUID) {
        guard !busy, sheet == nil, selection == folderID, folder?.rules.contains(rule) == true else { return }
        destination = .folder
        sheet = .editor(rule)
    }

    func startTemplate(_ template: RuleTemplate) {
        guard !busy, let folder else { return }
        // Templates are also available from an untouched new-rule sheet.
        if let sheet {
            guard case .editor(nil) = sheet else { return }
        }
        destination = .folder
        sheet = .editor(template.draft(existing: folder.rules))
    }

    func saveRule(_ rule: Rule) throws -> Bool {
        guard case .editor(let original) = sheet, original == nil || original?.id == rule.id else { return false }
        try Engine.validate(rule)
        return changeRules { rule.place(in: &$0) }
    }

    func confirmImport(source: Int) {
        guard case .restore(let backup) = sheet else { return }
        let rules = backup.rules(forIndex: source)
        guard !rules.isEmpty, changeRules({ $0.append(contentsOf: rules) }) else { return }
        destination = .folder
        sheet = nil
        tell("Imported \(rules.count) disabled rules.")
    }
}
