import Foundation
import MacFileSystem
import RuleCore
import Testing

@Suite @MainActor
struct WatchTimingTests {
    private func ageRule(_ age: Conditions.Age, days: Int) -> Rule {
        var rule = Rule(name: "Age check", extensions: ["pdf"], destination: "Archive")
        var constraint = Conditions()
        constraint.age = age
        constraint.days = String(days)
        rule.conditions = constraint
        return rule
    }

    @Test(arguments: [Conditions.Age.older, .within])
    func calendarBoundaryProducesExactlyOneChange(age: Conditions.Age) throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let pdf = "age.pdf"
        try inbox.write(pdf)
        try inbox.write("unrelated.txt")
        let files = try WatchRoot(folder: inbox.folder).snapshot()
        let modified = try #require(files[pdf]?.modificationDate)
        let boundary = try #require(Calendar.current.date(byAdding: .day, value: 7, to: modified))
        var rule = ageRule(age, days: 7)
        if age == .within {
            rule.ignore = true
            rule.destination = ""
        }
        var schedule = TimeEvaluation([rule])
        let all = Set(files.keys)
        #expect(schedule.ready(all, among: files, now: modified) == all)
        #expect(schedule.ready([], among: files, now: boundary).isEmpty)
        let later = boundary.addingTimeInterval(1)
        #expect(schedule.ready([], among: files, now: later) == [pdf])
        #expect(schedule.ready([], among: files, now: later).isEmpty)
        rule.enabled = false
        schedule = TimeEvaluation([rule])
        #expect(!schedule.awaitsChange(pdf))
        _ = schedule.ready(all, among: files, now: modified)
        #expect(schedule.ready([], among: files, now: later).isEmpty)
    }

    @Test func nestedAgeProtectionExpiresOnceInWatchAndPreview() throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let name = "invoice.pdf"
        try inbox.write(name)
        let files = try WatchRoot(folder: inbox.folder).snapshot()
        let start = try #require(files[name]?.modificationDate)
        var recent = RuleCondition(.age)
        recent.options.days = "2"
        recent.options.age = .within
        var none = RuleCondition(.group)
        none.match = RuleCondition.Match.none
        none.children = [recent, RuleCondition(.filename, text: "draft")]
        var all = RuleCondition(.group)
        all.children = [none, RuleCondition(.extensions, text: "pdf")]
        var folder = inbox.folder
        var rule = Rule(name: "Archive", extensions: [], destination: "Old")
        rule.additionalConditions = [all]
        folder.rules = [rule]
        var schedule = TimeEvaluation([rule])
        #expect(schedule.awaitsChange(name))
        #expect(schedule.ready([], among: files, now: start).isEmpty)
        #expect(try Engine.preview(folder, now: start).isEmpty)
        let later = start.addingTimeInterval(3 * 86400)
        #expect(schedule.ready([], among: files, now: later) == [name])
        #expect(schedule.ready([], among: files, now: later).isEmpty)
        #expect(try Engine.preview(folder, now: later).count == 1)
    }

    @Test func extraAgeRowsTriggerOnlyWhenTheCombinedWindowChanges() throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        let name = "invoice.pdf"
        try inbox.write(name)
        let files = try WatchRoot(folder: inbox.folder).snapshot()
        let modified = try #require(files[name]?.modificationDate)
        var rule = Rule(name: "Window", extensions: [], destination: "Archive")
        var lower = RuleCondition(.age)
        lower.options.days = "1"
        var upper = RuleCondition(.age)
        upper.options.age = .within
        upper.options.days = "3"
        rule.additionalConditions = [RuleCondition(.extensions, text: "PDF, jpg"), RuleCondition(.kind), lower, upper]
        var folder = inbox.folder
        folder.rules = [rule]
        var schedule = TimeEvaluation(folder.rules)
        #expect(schedule.awaitsChange(name))
        for day in 0...4 {
            let now = try #require(Calendar.current.date(byAdding: .day, value: day, to: modified))
            let due = schedule.ready([], among: files, now: now)
            #expect(due.contains(name) == (day == 2 || day == 4))
            #expect(try Engine.preview(folder, now: now).count == (day == 2 || day == 3 ? 1 : 0))
        }
    }

    @Test func periodicAgeCheckSurvivesQuitButLeavesInitialFilesAlone() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        var folder = inbox.folder
        folder.rules = [ageRule(.older, days: 2)]
        try inbox.write("initial.pdf")

        @MainActor final class WallClock { var time = Date() }
        let clock = WallClock()
        let watch = ArrivalWatcher(
            now: { clock.time }, reconciliationInterval: .milliseconds(125),
            onArrival: { _, names in inbox.deliveries.append(names) },
            onIssue: { _, description in inbox.issues.append(description) }
        )
        defer { watch.stop(folder.id) }
        try await watch.start(folder)
        try inbox.write("later.pdf")
        try await inbox.wait { !inbox.deliveries.isEmpty }
        let saved = try #require(watch.checkpoint(folderID: folder.id))
        watch.stop(folder.id)
        inbox.deliveries = []
        try await watch.start(folder, restoring: saved)
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(try Engine.preview(folder, now: clock.time).isEmpty)
        clock.time = try #require(Calendar.current.date(byAdding: .day, value: 3, to: clock.time))
        try await inbox.wait { inbox.deliveries.count >= 2 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(inbox.deliveries == [["later.pdf"], ["later.pdf"]])
        let moves = try Engine.preview(folder, only: inbox.deliveries.last, now: clock.time)
        #expect(moves.map(\.source.lastPathComponent) == ["later.pdf"])
        let plan = try #require(moves.first)
        #expect(watch.isCurrent(plan))
    }

    @Test func protectedPeerCanDisplaceAnArrivalOnlyAfterSettling() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        var folder = inbox.folder
        folder.rules[0].keepNewest = 1
        try inbox.write("baseline.pdf")
        let watch = inbox.watcher
        try await watch.start(folder)
        try inbox.write("arrival.pdf")
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(inbox.deliveries == [["arrival.pdf"]])

        // An in-place edit keeps the baseline identity protected. Only that
        // peer is changing, so it must still trigger a settling inspection.
        let edit = ContinuousClock.now
        try inbox.write("baseline.pdf", value: "updated in place")
        let plan = try #require(try Engine.preview(folder).first)
        #expect(plan.source.lastPathComponent == "arrival.pdf")
        #expect(!watch.isCurrent(plan))
        try await inbox.wait { inbox.deliveries.count >= 2 }
        #expect(edit.duration(to: .now) >= .milliseconds(1500))
        #expect(inbox.deliveries == [["arrival.pdf"], ["arrival.pdf"]])
        #expect(watch.isCurrent(plan))
    }

    @Test func differentAgeCutoffsAreRecomputedForEachPass() throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        try inbox.write("invoice.pdf")
        let files = try WatchRoot(folder: inbox.folder).snapshot()
        let modified = try #require(files["invoice.pdf"]?.modificationDate)
        let rules = [ageRule(.within, days: 2), ageRule(.older, days: 7)]
        var evaluation = TimeEvaluation(rules)
        for (days, changed) in [(0, false), (3, true), (4, false), (8, true), (9, false)] {
            let now = try #require(Calendar.current.date(byAdding: .day, value: days, to: modified))
            let due = evaluation.ready([], among: files, now: now)
            #expect(due == (changed ? ["invoice.pdf"] : []))
        }
    }

    @Test func aNewerPeerMustSettleBeforeDisplacingAnArrival() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        var folder = inbox.folder
        folder.rules[0].keepNewest = 1
        let watch = inbox.watcher
        try await watch.start(folder)
        try inbox.write("first.pdf")
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(try Engine.preview(folder).isEmpty)
        try inbox.write("second.pdf")
        let early = try #require(try Engine.preview(folder).first)
        #expect(!watch.isCurrent(early))
        try await Task.sleep(for: .milliseconds(550))
        let edit = ContinuousClock.now
        try inbox.write("second.pdf", value: "still downloading")
        let updated = try #require(try Engine.preview(folder).first)
        #expect(!watch.isCurrent(updated))
        try await inbox.wait { inbox.deliveries.count >= 2 }
        #expect(edit.duration(to: .now) >= .milliseconds(1500))
        #expect(inbox.deliveries.last == ["first.pdf", "second.pdf"])
        #expect(watch.isCurrent(updated))
        watch.didFail(folderID: folder.id, names: ["first.pdf"])
        watch.didRestore(folderID: folder.id, names: ["second.pdf"])
        try inbox.write("third.pdf")
        try await inbox.wait { inbox.deliveries.count >= 3 }
        #expect(inbox.deliveries.last == ["third.pdf"])
        #expect(!watch.isCurrent(updated))
    }

    @Test func editingRulesOnlyReplaysArrivalsAndRetriesFailures() async throws {
        let inbox = try WatchFixture()
        defer { try? inbox.cleanup() }
        var folder = inbox.folder
        try inbox.write("before.pdf")
        let watch = inbox.watcher
        try await watch.start(folder)
        let admitted: Set<String> = ["eligible.pdf", "failed.pdf", "restored.pdf"]
        for name in admitted { try inbox.write(name) }
        try await inbox.wait { Set(inbox.deliveries.joined()) == admitted }
        watch.didFail(folderID: folder.id, names: ["failed.pdf"])
        watch.didRestore(folderID: folder.id, names: ["restored.pdf"])
        folder.rules = [ageRule(.within, days: 5)]
        inbox.deliveries = []
        watch.updateRules(folder)
        try await inbox.wait { !inbox.deliveries.isEmpty }
        #expect(inbox.deliveries == [["failed.pdf", "eligible.pdf"]])
    }
}
