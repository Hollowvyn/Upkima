import FolderFeatures
import Foundation
import RuleCore
import Testing
@testable import FolderRules
@testable import MacFileSystem

@MainActor
struct PreviewSelectionTests {
    @Test func changesPreserveCountsAndExcludeBlockedFiles() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appending(component: "SimulatedTrash")
        let filed = root.appending(component: "Filed")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: filed, withIntermediateDirectories: false)
        for name in ["invoice.pdf", "duplicate.pdf", "old.txt", "untouched.png"] {
            try Data().write(to: root.appending(component: name))
        }
        try Data().write(to: filed.appending(component: "duplicate.pdf"))

        var folder = try WatchedFolder.selected(path: root.path)
        var trash = Rule(name: "Recycle", extensions: ["txt"], destination: "")
        trash.trash = true
        folder.rules = [Rule(name: "File", extensions: ["pdf"], destination: "Filed"), trash]
        var unmatched: [UnmatchedFile] = []
        let plans = try Engine.scan(folder, resolveTrash: { _ in try Destination.selected(path: bin.path) },
                                    report: { unmatched.append($0) })
        let review = await PreviewSelection.prepare(PreviewReport(plans: plans, unmatched: unmatched))
        let blocked = try #require(plans.first { $0.blockedReason != nil })
        let recycle = try #require(plans.first { $0.trash })

        #expect(review.selectedCount == 2)
        #expect(review.blockedCount == 1)
        #expect(review.selectedTrashCount == 1)
        review.setSelected(blocked, selected: true)
        review.setSelected(recycle, selected: false)
        review.setSelected(recycle, selected: false)
        #expect(review.selectedPlans.map(\.source.lastPathComponent) == ["invoice.pdf"])
        #expect(review.selectedCount == 1)
        #expect(review.selectedTrashCount == 0)

        review.toggleAll()
        #expect(review.selectedCount == 0)
        #expect(review.selectedPlans.isEmpty)
        review.setSelected(recycle, selected: true)
        #expect(review.selectedTrashCount == 1)
        #expect(review.selectedPlans == [recycle])
        review.toggleAll()
        #expect(review.selectedCount == 0)
        review.toggleAll()
        #expect(review.selectedCount == 2)
        #expect(review.selectedTrashCount == 1)
        #expect(!review.isSelected(blocked))

        review.displayUnmatched(true)
        review.setSelected(recycle, selected: false)
        review.removeFiles(named: ["duplicate.pdf", "old.txt", "untouched.png"])
        review.setSelected(recycle, selected: true)
        #expect(!review.isSelected(recycle))
        #expect(!review.showUnmatched)
        #expect(review.unmatched.isEmpty)
        #expect(review.blockedCount == 0)
        #expect(review.selectedTrashCount == 0)
        #expect(review.selectedCount == 1)
        #expect(review.selectedPlans == review.plans)
        let remaining = try #require(review.plans.first)
        review.removeFiles(named: ["invoice.pdf"])
        review.setSelected(remaining, selected: false)
        #expect(review.selectedCount == 0)
        #expect(review.blockedCount == 0)
    }

    @Test func switchingPagesPreservesSelectionButChangingRulesOrFoldersClearsIt() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppSession(directory: root.appending(component: "Store"), testing: true)
        await model.open()
        let inbox = root.appending(component: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data().write(to: inbox.appending(component: "invoice.pdf"))
        model.add(inbox)
        try #require(model.changeRules { $0 = [Rule(name: "File", extensions: ["pdf"], destination: "Filed")] })
        let folder = try #require(model.folder)
        let review = await PreviewSelection.prepare(try Engine.review(folder))
        model.review = review
        review.toggleAll()
        model.select(folder.id, page: .activity)
        var filter = ActivityFilter()
        filter.query = "invoice"
        model.activityModel.setFilter(filter)
        model.select(folder.id, page: .activity)
        #expect(model.activityModel.filter.query == "invoice")
        model.select(folder.id, page: .preview)
        #expect(model.review === review)
        #expect(model.review?.selectedCount == 0)
        #expect(model.activityModel.filter == ActivityFilter())
        try #require(model.changeRules { $0[0].destination = "Archive" })
        #expect(model.review == nil)
        model.review = review
        model.select(folder.id, page: .activity)
        model.activityModel.setFilter(filter)
        model.select(nil)
        #expect(model.review == nil)
        #expect(model.activityModel.filter == ActivityFilter())
    }
}
