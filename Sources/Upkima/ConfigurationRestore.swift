import AppKit
import MacFileSystem
import Observation
import RuleApplication
import RuleCore
import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationUndo {
    let before: Configuration
    let after: Configuration
}

@MainActor @Observable
final class ConfigurationReview: Identifiable {
    let before: Configuration
    let incoming: Configuration
    let paths: [String]
    let removed: [String]
    let replaced: Set<String>
    private(set) var approved: [String: WatchedFolder] = [:]
    var problem: String?
    var restoreUpdateCheck = false

    init(data: Data, current: Configuration, protectedPath: String) throws {
        let archive = try Backup.decode(data)
        let policy = PolicyDocument(archive.configuration)
        var proposed = try policy.resolved(root: nil, protectedPath: protectedPath)
        if archive.version >= 12 { proposed.sidebarGroups = archive.configuration.sidebarGroups }
        before = current
        incoming = proposed
        let originals = Set(current.folders.map(\.path))
        let sources = Set(proposed.folders.map(\.path))
        removed = originals.subtracting(sources).sorted()
        replaced = sources.intersection(originals)
        paths = sources.union(proposed.folders.flatMap { $0.rules.compactMap { $0.externalDestination?.path } }).sorted()
    }

    func approve(_ path: String, selected: URL) throws {
        guard paths.contains(path), PolicyDocument.normalized(try selected.resolvedDirectoryPath()) == path else {
            throw PolicyError("Select the exact folder shown in the review.")
        }
        approved[path] = try WatchedFolder.selected(path: path)
        problem = nil
    }

    func choose(_ path: String) {
        guard let selected = NSOpenPanel.chooseDirectory(prompt: "Approve Folder", message: "Choose \(path) on this Mac.") else { return }
        do { try approve(path, selected: selected) }
        catch { problem = error.localizedDescription }
    }

    func proposal(protectedPath: String) throws -> Configuration {
        guard paths.count == approved.count else { throw PolicyError("Approve every source and destination first.") }
        var base = before
        base.folders.removeAll { !replaced.contains($0.path) }
        base.sidebarGroups = []
        var next = try PolicyInstall.proposal(PolicyDocument(incoming, updatesSpecified: false),
                                               root: nil, previous: base, protectedPath: protectedPath)
        let byPath = Dictionary(uniqueKeysWithValues: next.folders.map { ($0.path, $0) })
        var identifiers: [UUID: UUID] = [:]
        next.folders = try incoming.folders.map { source in
            guard var pinned = byPath[source.path], approved[source.path]?.hasSameSelection(as: pinned) == true else {
                throw PolicyError("The selected source changed. Review the backup again.")
            }
            for target in pinned.rules.compactMap(\.externalDestination) {
                guard approved[target.path]?.selection == target.stamp else {
                    throw PolicyError("The selected destination changed. Review the backup again.")
                }
            }
            if let prior = before.folders.first(where: { $0.id == pinned.id }), prior.path != pinned.path {
                throw PolicyError("A folder identifier belongs to another path.")
            }
            identifiers[source.id] = pinned.id
            pinned.watching = false
            return pinned
        }
        for var group in incoming.sidebarGroups {
            group.members = Set(group.members.compactMap { identifiers[$0] })
            try next.setGroup(group)
        }
        if restoreUpdateCheck { next.checkUpdates = incoming.checkUpdates }
        try PolicyDocument.validate(next, protectedPath: protectedPath)
        return next
    }
}

extension AppSession {
    func chooseConfiguration() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Review a configuration backup. No changes are made until you approve the restore."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Backup.Invalid.format }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let bytes = try file.read(upToCount: Backup.maximumBytes + 1) ?? Data()
            restoreReview = try ConfigurationReview(data: bytes, current: config, protectedPath: directory.path)
        } catch { fail(error) }
    }

    func applyConfiguration(_ draft: ConfigurationReview) throws {
        guard restoreReview === draft, draft.before == config else { throw PolicyError("Review the latest configuration first.") }
        let next = try draft.proposal(protectedPath: directory.path)
        let undo = ConfigurationUndo(before: config, after: next)
        try installConfiguration(next)
        restoreUndo = undo
        restoreReview = nil
        tell("Configuration restored. Review each folder before starting Auto-Move.")
    }

    func undoConfiguration() throws {
        guard let undo = restoreUndo, undo.after == config else { throw PolicyError("Settings changed since restore.") }
        var previous = undo.before
        for i in previous.folders.indices { previous.folders[i].watching = false }
        try installConfiguration(previous)
        restoreUndo = nil
        tell("Previous configuration restored. Watches remain paused.")
    }

    private func installConfiguration(_ next: Configuration) throws {
        guard !busy, let rules, let runtime, runtime.executing == nil, runtime.manual == nil, editSession == nil else {
            throw PolicyError("Finish the current file operation or rule edit before restoring.")
        }
        // Publish only after the store has committed the entire proposal.
        let old = config
        try rules.commit(next, replacing: old)
        for folder in old.folders { runtime.stop(folder.id) }
        config = next
        review = nil
        router.select(next.folders.first?.id)
        activityModel.show(folder)
        folderAlerts.refresh(self)
    }
}

struct ConfigurationRestoreView: View {
    let model: AppSession
    @Bindable var draft: ConfigurationReview

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review configuration").font(.title2.bold())
            Text("\(draft.incoming.folders.count - draft.replaced.count) added  ·  \(draft.replaced.count) replaced  ·  \(draft.removed.count) removed  ·  \(draft.incoming.sidebarGroups.count) group\(draft.incoming.sidebarGroups.count == 1 ? "" : "s")")
            Text("Replace the folder list, groups and ordered rules. All watches start paused, including \(draft.incoming.folders.filter(\.watching).count) enabled in the backup. Pending automatic work is cleared. Files and Activity stay in place.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(draft.paths, id: \.self) { path in
                        HStack {
                            VStack(alignment: .leading) {
                                if let folder = draft.incoming.folders.first(where: { $0.path == path }) {
                                    Text("\(draft.replaced.contains(path) ? "Replace" : "Add") · \(folder.rules.count) rule\(folder.rules.count == 1 ? "" : "s")").fontWeight(.medium)
                                } else { Text("External destination").fontWeight(.medium) }
                                Text(path).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            Button(draft.approved[path] == nil ? "Choose…" : "Approved ✓") { draft.choose(path) }
                        }
                    }
                    ForEach(draft.removed, id: \.self) { Text("Remove from Upkima · \($0)").foregroundStyle(.orange) }
                    ForEach(draft.incoming.sidebarGroups) { Text("Group · \($0.name) · \($0.members.count) folders") }
                    Text("Keep local protections and add protected paths from the backup. Login and notification permissions stay local.")
                        .foregroundStyle(.secondary)
                    if draft.before.checkUpdates != draft.incoming.checkUpdates {
                        Toggle("Restore launch update checks (\(draft.incoming.checkUpdates ? "on" : "off"))", isOn: $draft.restoreUpdateCheck)
                    }
                }.padding(.trailing, 6)
            }
            if let problem = draft.problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { model.restoreReview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Replace Configuration") {
                    do { try model.applyConfiguration(draft) }
                    catch { draft.problem = error.localizedDescription }
                }.disabled(draft.approved.count != draft.paths.count)
            }
        }.padding(24).frame(width: 580, height: 500)
    }
}
