import Foundation
import RuleCore

/// Keep partially typed values and hidden options until preview or save.
struct RuleDraft: Equatable {
    enum Effect { case move, trash, protect, rename, sequence }

    let isNew: Bool
    var rule: Rule
    var extensions: String
    var limit: Bool
    var count: String
    let localSelection: FolderStamp?
    var actions: [RuleAction]
    var effect: Effect {
        didSet {
            guard isNew, oldValue != effect,
                  (oldValue == .move || oldValue == .trash),
                  (effect == .move || effect == .trash) else { return }
            for starter in [RuleTemplate.cleanup, .downloads, .screenshots] {
                let trashName = starter.title.replacingOccurrences(of: "Archive ", with: "Trash ")
                if effect == .trash && rule.name == starter.title { rule.name = trashName }
                if effect == .move && rule.name == trashName { rule.name = starter.title }
            }
        }
    }

    init(_ input: Rule?, in folder: WatchedFolder?) {
        let rule = input ?? Rule(name: "", extensions: [], destination: "")
        isNew = folder?.rules.contains { $0.id == rule.id } != true
        self.rule = rule
        localSelection = folder?.selection
        extensions = rule.extensions.joined(separator: ", ")
        limit = rule.keepNewest != nil
        count = String(rule.keepNewest ?? 20)
        actions = rule.orderedActions ?? [RuleAction(.rename, rule.prefix), RuleAction(.move, rule.destination)]
        if rule.orderedActions != nil { effect = .sequence }
        else if rule.ignore == true { effect = .protect }
        else if rule.trash == true { effect = .trash }
        else if rule.renameInPlace == true { effect = .rename }
        else { effect = .move }
    }

    var conditions: Conditions {
        get { rule.conditions ?? Conditions() }
        set {
            var value = newValue
            if value.age == .any && conditions.age != .any {
                value.days = ""
                value.ageBasis = nil
            }
            if value.sizeOperator == .any && conditions.sizeOperator != .any {
                value.amount = ""
                value.unit = .mib
            }
            rule.conditions = value == Conditions() ? nil : value
        }
    }

    var rows: [RuleCondition] {
        get { rule.additionalConditions ?? [] }
        set { rule.additionalConditions = newValue.isEmpty ? nil : newValue }
    }

    var hasRetention: Bool { (limit && effect != .rename && effect != .sequence) || rule.isTimed }
    var canWatch: Bool { rule.enabled && effect != .protect }
    var hasInput: Bool {
        rule.filenamePattern != nil || !rows.isEmpty || !rule.name.isEmpty || !extensions.isEmpty || !rule.contains.isEmpty || rule.captureKind != nil
    }
    var usesLifecycleOptions: Bool {
        rule.documentMatch != nil || effect == .sequence || effect == .rename || (effect == .move && (rule.datedArchive == true || rule.dateFolders != nil))
            || rows.contains(where: \.isTimed) || rule.captureKind != nil || (conditions.ageBasis ?? .modified) != .modified
    }

    var supportsConflictPolicy: Bool {
        (effect == .move && rule.datedArchive != true) || (effect == .rename && rule.captureKind == nil)
    }

    var parsedRule: Rule {
        var result = rule
        result.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entered = extensions.trimmingCharacters(in: .whitespacesAndNewlines)
        result.extensions = entered.isEmpty ? [] : entered.components(separatedBy: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        result.orderedActions = effect == .sequence ? actions : nil
        result.ignore = effect == .protect ? true : nil
        result.trash = effect == .trash ? true : nil
        result.renameInPlace = effect == .rename ? true : nil
        result.datedArchive = effect == .move && rule.datedArchive == true ? true : nil
        if effect != .move || result.datedArchive == true { result.dateFolders = nil }
        if !supportsConflictPolicy { result.conflictPolicy = nil }
        result.keepNewest = nil
        if limit && effect != .protect && effect != .rename && effect != .sequence {
            // Invalid input must reach validation, never silently turn retention off.
            result.keepNewest = count.allSatisfy { $0.isNumber && $0.isASCII } ? Int(count) ?? 0 : 0
        }
        if result.renamePattern != nil { result.prefix = "" }
        if effect != .move {
            if effect != .rename || result.captureKind != nil {
                result.prefix = ""
                result.renamePattern = nil
            }
            result.externalDestination = nil
            result.needsDestination = nil
            result.destination = ""
        } else if result.datedArchive == true {
            result.prefix = ""
            result.renamePattern = nil
        }
        return result
    }
}
