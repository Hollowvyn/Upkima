import Darwin
import Foundation
import MacFileSystem
import RuleCore
import Testing

func applyPlan(_ plan: Plan) throws {
    _ = try Engine.perform(Engine.prepare(plan))
}

private let invoices = Rule(name: "Invoices", extensions: ["pdf", "JPG"], contains: "invoice",
                            destination: "Accounts", prefix: "Filed - ")

private func withInbox(_ test: (URL, WatchedFolder) throws -> Void) throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let inbox = root.appending(component: "Inbox")
    try manager.createDirectory(at: inbox, withIntermediateDirectories: false)
    try test(inbox, WatchedFolder(path: inbox.path, rules: [invoices]))
}

struct EngineTests {
    @Test func firstMatchingEnabledRulePreservesOriginalFilename() throws {
        try withInbox { inbox, folder in
            var folder = folder
            var disabled = Rule(name: "Disabled", extensions: ["pdf"], destination: "Wrong")
            disabled.enabled = false
            let documents = Rule(name: "All PDFs", extensions: ["PDF"], destination: "Documents")
            folder.rules = [disabled, invoices, documents]
            let name = "Résumé Invoice #7 %2F.PdF"
            let original = inbox.appending(component: name)
            let contents = Data("Test fixture".utf8)
            try contents.write(to: original)
            try Data().write(to: inbox.appending(component: "Letter.pdf"))
            try Data().write(to: inbox.appending(component: "Letter.jpg"))
            try Data().write(to: inbox.appending(component: "INVOICE.txt"))

            let plans = try Engine.preview(folder)
            #expect(plans.count == 2)
            let plan = try #require(plans.first { $0.ruleID == invoices.id })
            #expect(plans.contains { $0.ruleID == documents.id && $0.source.lastPathComponent == "Letter.pdf" })
            #expect(plan.folderID == folder.id)
            #expect(plan.source.path == original.path)
            #expect(plan.destination.path == inbox.path + "/Accounts/Filed - " + name)
            #expect(plan.blockedReason == nil)
            #expect(!FileManager.default.fileExists(atPath: inbox.path + "/Accounts"))
            #expect(try Data(contentsOf: original) == contents)

            try applyPlan(plan)
            #expect(!FileManager.default.fileExists(atPath: original.path))
            #expect(try Data(contentsOf: plan.destination) == contents)
            #expect(try Engine.preview(folder).map(\.ruleID) == [documents.id])
            #expect(throws: (any Error).self) { try applyPlan(plan) }
        }
    }

    @Test func arrivalSubsetAllowsOnlyDirectChildren() throws {
        try withInbox { inbox, folder in
            let manager = FileManager.default
            let nested = inbox.appending(component: "More")
            try manager.createDirectory(at: nested, withIntermediateDirectories: false)
            for filename in ["Invoice.jpg", "Invoice2.jpg", "More/Invoice3.jpg", "../Invoice4.jpg"] {
                try Data().write(to: inbox.appending(path: filename))
            }
            let subset: Set<String> = ["Invoice.jpg", "More/Invoice3.jpg", "../Invoice4.jpg",
                                       inbox.path + "/Invoice2.jpg", "Invoice2.jpg\0x.jpg"]
            let plans = try Engine.preview(folder, only: subset)
            #expect(plans.map(\.source.lastPathComponent) == ["Invoice.jpg"])
            #expect(try Engine.preview(folder, only: []).isEmpty)
        }
    }

    @Test func hiddenLinksDirectoriesAndBusyDownloadsAreSkipped() throws {
        try withInbox { inbox, folder in
            let manager = FileManager.default
            for name in [".Invoice.jpg", "~$Invoice.jpg", "Invoice.jpg", "Invoice.jpg.part", "Invoice2.pdf"] {
                try Data().write(to: inbox.appending(component: name))
            }
            let hidden = inbox.appending(component: "Invoice2.pdf")
            try #require(chflags(hidden.path, UInt32(UF_HIDDEN)) == 0)
            try manager.createDirectory(at: inbox.appending(component: "Invoice3.pdf"),
                                        withIntermediateDirectories: false)
            try manager.createSymbolicLink(at: inbox.appending(component: "Invoice4.jpg"), withDestinationURL: hidden)
            #expect(try Engine.preview(folder).isEmpty)
        }
    }

    @Test func rechecksCollisionsBeforeMovingAndReportsBlockedPlans() throws {
        try withInbox { inbox, folder in
            let manager = FileManager.default
            try Data([1]).write(to: inbox.appending(component: "Invoice.pdf"))
            let before = try #require(Engine.preview(folder).first)
            try manager.createDirectory(at: before.destination.deletingLastPathComponent(),
                                        withIntermediateDirectories: false)
            try Data([2]).write(to: before.destination)
            #expect(throws: (any Error).self) { try applyPlan(before) }
            let blocked = try #require(Engine.preview(folder).first)
            #expect(blocked.blockedReason != nil)
            #expect(throws: (any Error).self) { try applyPlan(blocked) }
            #expect(try Data(contentsOf: before.source) == Data([1]))
            #expect(try Data(contentsOf: before.destination) == Data([2]))
        }
    }

    @Test func danglingLinkAtDestinationCountsAsOccupied() throws {
        try withInbox { inbox, folder in
            let manager = FileManager.default
            try Data([1]).write(to: inbox.appending(component: "Invoice.pdf"))
            let plan = try #require(Engine.preview(folder).first)
            try manager.createDirectory(at: plan.destination.deletingLastPathComponent(),
                                        withIntermediateDirectories: false)
            try manager.createSymbolicLink(atPath: plan.destination.path, withDestinationPath: "missing")
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            #expect(throws: (any Error).self) { try applyPlan(plan) }
            #expect(try manager.destinationOfSymbolicLink(atPath: plan.destination.path) == "missing")
            #expect(manager.fileExists(atPath: plan.source.path))
        }
    }

    @Test func sameDestinationInOneBatchHasOnlyOneWinner() throws {
        try withInbox { inbox, folder in
            var folder = folder
            folder.rules = [
                Rule(name: "Already filed", extensions: ["pdf"], contains: "Filed - ", destination: "Accounts"),
                invoices
            ]
            for name in ["Invoice.pdf", "Filed - Invoice.pdf", "Invoice 2.pdf"] {
                try Data([1]).write(to: inbox.appending(component: name))
            }
            let plans = try Engine.preview(folder)
            let accepted = plans.filter { $0.blockedReason == nil }
            #expect(plans.count == 3)
            #expect(accepted.count == 2)
            try accepted.forEach(applyPlan)
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
        }
    }

    @Test func symlinkedRootOrDestinationCannotRedirectAMove() throws {
        try withInbox { inbox, folder in
            let manager = FileManager.default
            let root = inbox.deletingLastPathComponent()
            try Data([1]).write(to: inbox.appending(component: "Invoice.pdf"))
            let before = try #require(Engine.preview(folder).first)
            try manager.createSymbolicLink(at: inbox.appending(component: invoices.destination),
                                           withDestinationURL: root)
            #expect(throws: (any Error).self) { try applyPlan(before) }
            #expect(try Engine.preview(folder).first?.blockedReason != nil)
            #expect(!manager.fileExists(atPath: root.appending(component: before.destination.lastPathComponent).path))

            let link = root.appending(component: "Alias")
            try manager.createSymbolicLink(at: link, withDestinationURL: inbox)
            let redirected = WatchedFolder(path: link.path, rules: [invoices])
            #expect(throws: (any Error).self) { try Engine.preview(redirected) }
        }
    }

    @Test func staleSourceOrReplacedDestinationStopsMove() throws {
        try withInbox { inbox, folder in
            let manager = FileManager.default
            let source = inbox.appending(component: "Invoice.pdf")
            try Data([1]).write(to: source)
            let plan = try #require(Engine.preview(folder).first)
            try Data([1]).write(to: source, options: .atomic)
            #expect(throws: (any Error).self) { try applyPlan(plan) }

            let destination = plan.destination.deletingLastPathComponent()
            try manager.createDirectory(at: destination, withIntermediateDirectories: false)
            let second = try #require(Engine.preview(folder).first)
            try manager.moveItem(at: destination, to: inbox.appending(component: "Old"))
            try manager.createDirectory(at: destination, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try applyPlan(second) }
            #expect(manager.fileExists(atPath: source.path))
        }
    }

    @Test func unsafeRuleInputsAreRejected() throws {
        for badName in ["", "..", ".", ".Hidden", "/absolute", "a/b", "../x", "a:b", "a\\b", "with\nnewline",
                        "null\0x", "end ", " name", "x\u{202E}txt", String(repeating: "é", count: 128)] {
            var rule = invoices
            rule.destination = badName
            #expect(throws: (any Error).self) { try Engine.validate(rule) }
        }
        for badPrefix in ["../", "x/", "é:", "x\n", "\0", ".hidden"] {
            var rule = invoices
            rule.prefix = badPrefix
            #expect(throws: (any Error).self) { try Engine.validate(rule) }
        }
        var unrestricted = invoices
        unrestricted.extensions = []
        try Engine.validate(unrestricted) // The name alone is a usable condition.
        unrestricted.contains = ""
        #expect(throws: (any Error).self) { try Engine.validate(unrestricted) }
        for extensions in [[""], [".pdf"], ["*"], ["jpg", "JPG"], ["tar.gz"], ["p/ng"]] {
            var rule = invoices
            rule.extensions = extensions
            #expect(throws: (any Error).self) { try Engine.validate(rule) }
        }
    }

    @Test func excessivelyLongResultIsBlockedWithoutTruncation() throws {
        try withInbox { inbox, folder in
            var folder = folder
            folder.rules[0].prefix = String(repeating: "x", count: 250)
            try Data().write(to: inbox.appending(component: "Invoice.pdf"))
            let plan = try #require(Engine.preview(folder).first)
            #expect(plan.blockedReason != nil)
            #expect(throws: (any Error).self) { try applyPlan(plan) }
            #expect(FileManager.default.fileExists(atPath: plan.source.path))
        }
    }
}
