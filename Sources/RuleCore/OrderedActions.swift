import Foundation

public struct RuleAction: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case rename, move, copy
        public var label: String {
            switch self {
            case .rename: "Add prefix"
            case .move: "Move into"
            case .copy: "Copy into"
            }
        }
    }

    public var kind: Kind
    public var value: String
    public init(_ kind: Kind, _ value: String) {
        self.kind = kind
        self.value = value
    }
}

extension Rule {
    package func validateActions(_ actions: [RuleAction]) throws {
        guard (2...5).contains(actions.count), destination.isEmpty, prefix.isEmpty,
              externalDestination == nil, needsDestination != true, renamePattern == nil,
              ignore != true, trash != true, renameInPlace != true, datedArchive != true,
              dateFolders == nil, conflictPolicy == nil, keepNewest == nil else {
            throw RuleError("Use two to five ordered actions without another destination or retention limit.")
        }
        for action in actions {
            guard !action.value.isEmpty, Engine.safeName(action.value + (action.kind == .rename ? "x" : "")) else {
                throw RuleError("Enter a visible subfolder name or a prefix for each action.")
            }
        }
    }
}

package struct ActionOutput: Equatable, Codable, Sendable {
    package let kind: RuleAction.Kind
    package let url: URL
    package let parent: Identity?

    package init(kind: RuleAction.Kind, url: URL, parent: Identity?) {
        self.kind = kind
        self.url = url
        self.parent = parent
    }
}

extension Plan {
    public var actionPreview: [String] {
        outputs.enumerated().map { index, output in
            let relative = output.url.path.dropFirst(source.deletingLastPathComponent().path.count + 1)
            return "\(index + 1). \(output.kind.rawValue.capitalized) → \(sourcePrefix)\(relative)"
        }
    }

    /// The next source must be the observed result of the previous operation.
    /// Only the destination comes from the projected sequence.
    package func following(_ receipt: MoveReceipt, to output: ActionOutput) throws -> Plan {
        guard let observed = receipt.result, receipt.target == destination.lastPathComponent,
              receipt.original == original, receipt.rootID == root else {
            throw RuleError("Couldn’t verify the previous action. Review Activity before continuing.")
        }
        var next = Plan(folderID: folderID, ruleID: ruleID, ruleName: ruleName,
                        source: destination, destination: output.url, trash: false,
                        externalDestination: nil, root: receipt.destinationID, original: observed)
        next.nested = nested
        if receipt.isInPlace != true {
            next.nested = NestedParent(path: nested?.path ?? receipt.rootPath, root: nested?.root ?? receipt.rootStamp,
                                       relative: sourcePrefix + receipt.folder,
                                       chain: (nested?.chain ?? []) + [receipt.destinationID])
        }
        next.renameInPlace = output.kind == .rename
        next.copyFile = output.kind == .copy
        next.destinationFolder = output.parent
        return next
    }
}
