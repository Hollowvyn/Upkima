@testable import FolderFeatures
import MacFileSystem
import RuleApplication
import AppUpdatesFeature
import Foundation
import RuleCore
import Testing
@testable import FolderRules

@MainActor @Test func automaticMovesPruneAnOpenPreviewAndRespectFailedAndRestoredFiles() async throws {
    let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let inbox = root.appending(component: "Inbox")
    let manager = FileManager.default
    try manager.createDirectory(at: inbox, withIntermediateDirectories: true)
    let model = AppSession(directory: root.appending(component: "Store"), testing: true)
    await model.open()
    model.add(inbox)
    try #require(model.changeRules { $0 = [Rule(name: "Invoices", extensions: ["pdf"], destination: "Filed")] })
    for name in ["invoice.pdf", "keep.pdf", "standby.pdf", "readme.txt"] {
        try Data(name.utf8).write(to: inbox.appending(component: name))
    }

    func waitForWork(historyCount: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.work != nil || model.history.count < historyCount {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(model.failure == nil && model.progress == nil)
    }

    model.preview()
    try await waitForWork(historyCount: 0)
    let review = try #require(model.review)
    try #require(review.plans.count == 3 && review.unmatched.count == 1)
    let keep = try #require(review.plans.first { $0.source.lastPathComponent == "keep.pdf" })
    review.setSelected(keep, selected: false)
    try Data("changed".utf8).write(to: inbox.appending(component: "standby.pdf"), options: .atomic)
    model.applySelection()
    try await waitForWork(historyCount: 2)
    try #require(model.history.filter { $0.error != nil }.count == 1)
    try #require(model.review == nil && model.latestBatch.count == 1)
    try #require(manager.fileExists(atPath: inbox.appending(component: "keep.pdf").path))

    model.undoLast()
    try await waitForWork(historyCount: 2)
    try #require(manager.fileExists(atPath: inbox.appending(component: "invoice.pdf").path))
    try Data("second".utf8).write(to: inbox.appending(component: "second.pdf"))

    model.preview()
    try await waitForWork(historyCount: 2)
    let prior = try #require(model.review)
    try #require(prior.selectedCount == 4)

    model.toggleWatch(includingExisting: true)
    try await waitForWork(historyCount: 4)
    try #require(prior.selectedCount == 2)
    try #require(prior.selectedPlans.map(\.source.lastPathComponent) == ["invoice.pdf", "standby.pdf"])
    try #require(model.latestBatch.count == 2 && model.activity.count == 4)

    model.undoLast()
    try await waitForWork(historyCount: 4)
    try #require(model.review == nil && model.latestBatch.isEmpty)
    model.toggleWatch()
    #expect(model.active.isEmpty)
}
