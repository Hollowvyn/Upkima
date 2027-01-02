import RuleApplication
import FolderFeatures
import Foundation
import RuleCore

extension AppSession {
    func updateRule(_ rule: Rule, at index: Int, in folderID: UUID, change: RuleChange) {
        // A menu or confirmation can outlive the folder or row it opened on.
        guard sheet == nil, let folder, folder.id == folderID,
              folder.rules.indices.contains(index), folder.rules[index] == rule else { return }
        switch change {
        case .enabled(let value):
            guard rule.enabled != value, !value || rule.needsDestination != true else { return }
            if value, let match = rule.documentMatch, match.approval == nil || match.approval != folder.selection {
                tell("Edit this rule to approve text access for the folder.", error: true)
                return
            }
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
        router.select(selection, page: page)
        sheet = .editor(nil)
    }

    func editRule(_ rule: Rule, in folderID: UUID) {
        guard !busy, sheet == nil, selection == folderID, folder?.rules.contains(rule) == true else { return }
        router.select(selection, page: page)
        sheet = .editor(rule)
    }

    func startTemplate(_ template: RuleTemplate) {
        guard !busy, let folder else { return }
        // Templates are also available from an untouched new-rule sheet.
        if let sheet {
            guard case .editor(nil) = sheet else { return }
        }
        router.select(selection, page: page)
        sheet = .editor(template.draft(existing: folder.rules))
    }

    func saveRule(_ rule: Rule, start: Bool? = nil) throws -> Bool {
        guard case .editor(let original) = sheet, original == nil || original?.id == rule.id,
              let session = editSession, let rules, let runtime else { return false }
        var approved: WatchedFolder?
        if let start {
            guard !session.folder.watching, rule.enabled, rule.ignore != true else {
                throw StorageError("This watch changed. Review the rule before starting.")
            }
            var proposal = session.folder
            rule.place(in: &proposal.rules)
            proposal.includeExisting = start
            proposal.watching = true
            guard approveAutomaticTrash(proposal) else {
                throw StorageError("Approval declined. The draft is still open.")
            }
            approved = proposal
        }
        config = try rules.save(rule, session: session, current: config,
                                approve: approveAutomaticTrash)
        if let folder { runtime.didSave(folder) }
        review = nil
        router.select(session.folder.id)
        notice = nil
        runtime.endEdit(session)
        editSession = nil
        if let start { toggleWatch(includingExisting: start, approved: approved) }
        return true
    }

    func beginRuleCopy(_ initial: Rule?) {
        guard !busy, !hasPresentation, let folder, !folder.rules.isEmpty else { return }
        if let initial, !folder.rules.contains(initial) { return }
        guard config.folders.count > 1 else {
            tell("Add another folder before copying rules.", error: true)
            return
        }
        sheet = .copyRules(folder, initial?.id)
    }

    func copyRules(_ ids: Set<UUID>, to target: WatchedFolder, presentation: UUID) throws {
        guard !busy, presentedSheet?.id == presentation, case .copyRules(let source, _) = sheet,
              folder == source, target.id != source.id, let index = config.folders.firstIndex(of: target),
              !ids.isEmpty, let rules else {
            throw StorageError("The folders changed. Reopen Copy Rules and review your selection.")
        }
        let copies = source.rules.filter { ids.contains($0.id) }.map { $0.copyForReview() }
        guard copies.count == ids.count else { throw StorageError("Review the selected rules again.") }
        for rule in copies { try Engine.validate(rule) }
        var next = config
        next.folders[index].rules.append(contentsOf: copies)
        // The enabled inputs are identical. Avoid replaying arrivals or scheduling cleanup.
        try rules.commit(next, replacing: config)
        config = next
        sheet = nil
        select(target.id)
        tell(copies.count == 1 ? "Copied 1 disabled rule." : "Copied \(copies.count) disabled rules.")
    }

    func confirmImport(source: Int) {
        guard case .restore(let backup) = sheet else { return }
        let rules = backup.rules(forIndex: source)
        guard !rules.isEmpty, changeRules({ $0.append(contentsOf: rules) }) else { return }
        router.select(selection, page: page)
        sheet = nil
        tell("Imported \(rules.count) disabled rules.")
    }
}
