import Foundation

/// Sidebar order is independent of the order in which folders are watched.
package struct FolderGroup: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package var name: String
    package var members: Set<UUID>
    package var collapsed: Bool

    package init(name: String = "", members: Set<UUID> = []) {
        id = UUID()
        self.name = name
        self.members = members
        collapsed = false
    }
}

extension Configuration {
    package mutating func setGroup(_ draft: FolderGroup) throws {
        var group = draft
        group.name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(group.name.count),
              group.name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw RuleError("Use a group name of 1–80 characters on one line.")
        }
        guard !sidebarGroups.contains(where: {
            $0.id != group.id && $0.name.localizedCaseInsensitiveCompare(group.name) == .orderedSame
        }) else { throw RuleError("Choose a different name. This group already exists.") }
        guard group.members.isSubset(of: Set(folders.map(\.id))) else {
            throw RuleError("A folder was removed. Review the group again.")
        }
        for index in sidebarGroups.indices {
            sidebarGroups[index].members.subtract(group.members)
        }
        if let index = sidebarGroups.firstIndex(where: { $0.id == group.id }) {
            sidebarGroups[index] = group
        } else {
            sidebarGroups.append(group)
        }
    }

    package mutating func removeFolder(id: UUID) {
        folders.removeAll { $0.id == id }
        for index in sidebarGroups.indices { sidebarGroups[index].members.remove(id) }
    }
}
