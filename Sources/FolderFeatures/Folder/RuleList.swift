import SharedUI
import RuleCore
import SwiftUI

struct RuleList: View {
    let model: FolderScreen
    let folder: WatchedFolder

    var body: some View {
        HStack {
            Text("First match wins, top to bottom.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            TemplateMenu(model: model)
            Button("New Rule", systemImage: "plus", action: { model.send(.newRule) })
                .buttonStyle(ActionStyle(primary: false))
        }.padding(.vertical, 16)
        if let days = folder.archiveRetentionDays {
            Label("Archive review · Trash unchanged tracked files after \(days) days in archive.",
                  systemImage: "archivebox")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
        }
        ScrollView {
            LazyVStack(spacing: 9) {
                ForEach(Array(folder.rules.enumerated()), id: \.element.id) { index, rule in
                    RuleRow(model: model, folderID: folder.id, rule: rule, index: index, total: folder.rules.count)
                }
            }
        }
        Divider()
        HStack {
            WatchStatus(watching: model.watching, waiting: folder.watching && !model.watching,
                        cleanup: folder.hasCleanup,
                        includeExisting: folder.includeExisting == true)
            Spacer()
            Button("Preview Matches", systemImage: "eye", action: { model.send(.preview) })
                .buttonStyle(ActionStyle()).disabled(!model.canPreview).help("Preview matches (⌘R)")
        }.padding(.vertical, 16)
    }
}

private struct WatchStatus: View {
    let watching: Bool
    let waiting: Bool
    let cleanup: Bool
    let includeExisting: Bool

    private var title: String {
        if waiting { return "Auto-move is waiting" }
        guard watching else { return "Auto-move is off" }
        return cleanup ? "Automatic cleanup is on" : "Auto-move is on"
    }

    private var detail: String {
        if waiting { return "Reconnect the original drive or pause this watch." }
        guard watching else { return "Choose Start Auto-Move to run enabled rules." }
        if cleanup {
            return includeExisting ? "Checks this folder every minute and on arrivals."
                                   : "Only new arrivals are checked as they age."
        }
        return includeExisting ? "Matches run on start, on rule edits and as files arrive."
                               : "Catches up after quitting. Pause to skip new arrivals."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium).foregroundStyle(watching ? Color.pine : .primary)
            Text(detail).foregroundStyle(.secondary).font(.callout)
            if watching {
                Text("Transfers wait for 5–30 seconds without changes. Preview shows pending files.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RuleRow: View {
    let model: FolderScreen
    let folderID: UUID
    let rule: Rule
    let index: Int
    let total: Int

    private var enabled: Binding<Bool> {
        Binding(get: { rule.enabled }, set: { value in
            change(.enabled(value))
        })
    }

    var body: some View {
        HStack(spacing: 13) {
            Text("\(index + 1)").font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.pine).frame(width: 28, height: 28)
                .background(Color.pine.opacity(0.09), in: .circle)
            Button(action: edit) { RuleSummary(rule: rule) }
                .buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.6).help("Edit \(rule.name)")
            Toggle("Enable \(rule.name)", isOn: enabled)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(rule.needsDestination == true ||
                    (!rule.enabled && rule.documentMatch != nil && rule.documentMatch?.approval == nil))
            Menu {
                Button("Edit Rule…", action: edit)
                Button("Copy to Folder…") { model.send(.copyRules(rule)) }
                Button("Move Up") { change(.moveUp) }.disabled(index == 0)
                Button("Move Down") { change(.moveDown) }.disabled(index + 1 == total)
                Divider()
                Button("Delete Rule…", role: .destructive, action: delete)
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton)
                .menuIndicator(.hidden).fixedSize().accessibilityLabel("Rule options")
        }.padding(15).background(Color.primary.opacity(0.024), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hairline))
    }

    private func edit() { model.send(.edit(rule)) }

    private func change(_ change: RuleChange) {
        model.send(.update(rule, index, change))
    }

    private func delete() {
        change(.delete)
    }
}

private struct RuleSummary: View {
    let rule: Rule

    var body: some View {
        let filter = rule.filterSummary
        let output = rule.outputSummary
        VStack(alignment: .leading, spacing: 6) {
            Text(rule.name).font(.system(size: 14, weight: .semibold))
            Text(filter).foregroundStyle(.secondary).help(filter)
            HStack(spacing: 6) {
                Image(systemName: rule.outputSymbol)
                Text(output).truncationMode(.middle).help(output)
            }.foregroundStyle(rule.trash == true ? Color.orange : Color.pine)
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
}

extension Rule {
    var filterSummary: String {
        var parts: [String] = []
        if let documentMatch {
            parts.append(documentMatch.approval == nil ? "Edit to approve local text access" : "Local text filter")
        }
        if let keepNewest { parts.append("Keep newest \(keepNewest)") }
        if !extensions.isEmpty { parts.append(extensions.map { "." + $0 }.joined(separator: ", ")) }
        let comparison = conditions?.nameOperator.rawValue ?? "contains"
        if !contains.isEmpty { parts.append("name \(comparison) “\(contains)”") }
        if let filenamePattern { parts.append(filenamePattern.text) }
        if let captureKind {
            parts.append(captureKind == .screenshot ? "macOS screenshot" : "macOS screen recording")
        }
        if let info = conditions?.summary, !info.isEmpty { parts.append(info) }
        if let rows = additionalConditions { parts.append(contentsOf: rows.map(\.summary)) }
        return parts.joined(separator: " · ")
    }

    var outputSummary: String {
        if ignore == true { return "Keep in place · Skip later rules" }
        if trash == true { return "Move to macOS Trash" }
        if needsDestination == true { return "Edit to choose a destination" }
        if renameInPlace == true {
            if captureKind == nil { return "Rename in place · " + (renamePattern ?? prefix + "{filename}") }
            let marker = captureKind == .screenRecording ? "screen-recording" : "screenshot"
            return "Rename in place · YYYY-MM-DD_HHmmss_\(marker)"
        }
        if datedArchive == true { return destination + "/YYYY-MM-DD/{filename}" }
        if let dateFolders {
            return destinationLabel + "/" + dateFolders.layout.rawValue + "/" + (renamePattern ?? prefix + "{filename}") + " · " + dateFolders.source.rawValue
        }
        return destinationLabel + "/" + (renamePattern ?? prefix + "{filename}")
    }

    var outputSymbol: String {
        if ignore == true { return "shield" }
        if trash == true { return "trash" }
        if renameInPlace == true { return "pencil" }
        if datedArchive == true { return "archivebox" }
        return "folder"
    }
}
