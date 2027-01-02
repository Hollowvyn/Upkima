import Foundation
import Observation
import RuleCore

package enum Page: String, CaseIterable {
    case rules = "Rules", preview = "Preview", activity = "Activity"
}

package enum RuleChange: Equatable {
    case enabled(Bool), moveUp, moveDown, delete
}

package enum FolderAction {
    case reselect, select(Page), watch(Bool?), reveal, requestFileSettings, removeFolder
    case recursionDepth(Int?)
    case archiveRetention(Int?)
    case newRule, edit(Rule), update(Rule, Int, RuleChange), template(RuleTemplate)
    case preview, applySelection, undoLast, undo(Activity)
    case importRules, confirmImport(Int), copyRules(Rule?)
}

/// Immutable screen input. Live state belongs to the two independently
/// observed screen models. Neither the store nor either worker is visible.
@MainActor
package struct FolderScreen {
    let folder: WatchedFolder
    let page: Page
    let health: () -> WatchHealth?
    let watching: Bool
    let issue: String?
    let loading: Bool
    let review: PreviewSelection?
    let activityModel: ActivityViewModel
    let send: (FolderAction) -> Void
    let save: (Rule, Bool?) throws -> Void
    let chooseDestination: () throws -> Destination?
    let sample: @Sendable (WatchedFolder, Rule) async throws -> DraftPreview

    var canWatch: Bool { folder.rules.contains { $0.enabled && $0.ignore != true } }
    var canPreview: Bool { folder.archiveRetentionDays != nil || folder.rules.contains(where: \.enabled) }

    package init(folder: WatchedFolder, page: Page, watching: Bool, health: @escaping () -> WatchHealth? = { nil }, issue: String?,
                 loading: Bool, review: PreviewSelection?, activityModel: ActivityViewModel,
                 send: @escaping (FolderAction) -> Void, save: @escaping (Rule, Bool?) throws -> Void,
                 chooseDestination: @escaping () throws -> Destination?,
                 sample: @escaping @Sendable (WatchedFolder, Rule) async throws -> DraftPreview) {
        self.folder = folder
        self.page = page
        self.health = health
        self.watching = watching
        self.issue = issue
        self.loading = loading
        self.review = review
        self.activityModel = activityModel
        self.send = send
        self.save = save
        self.chooseDestination = chooseDestination
        self.sample = sample
    }
}

@MainActor @Observable
package final class ActivityViewModel {
    package private(set) var filter = ActivityFilter()
    package private(set) var history: [Activity] = []
    package private(set) var folder: WatchedFolder?
    package init() {}

    package func setFilter(_ filter: ActivityFilter) { self.filter = filter }
    package func show(_ folder: WatchedFolder?) {
        if self.folder?.id != folder?.id { filter = ActivityFilter() }
        self.folder = folder
    }
    package func refresh(_ entries: [Activity]) { history = entries }
    package var rows: [Activity] { history.filter { $0.folderID == folder?.id } }
    package func canRestore(_ entry: Activity) -> Bool {
        guard let folder, folder.id == entry.folderID, entry.canUndo else { return false }
        return entry.receipt?.matches(folder) == true
    }
    package var latestBatchID: UUID? { history.first { canRestore($0) }?.batchID }
    package var latestBatch: [Activity] {
        guard let batch = latestBatchID else { return [] }
        return history.filter { $0.batchID == batch && canRestore($0) }
    }
}
