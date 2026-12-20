import SwiftUI
import RuleCore

struct FolderView: View {
    let model: Workspace
    let folder: WatchedFolder
    private var isWatching: Bool { model.active.contains(folder.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            HStack(spacing: 21) {
                ForEach(Page.allCases, id: \.self) { page in
                    Button { model.select(folder.id, page: page) } label: {
                        Text(page.rawValue).fontWeight(.medium)
                            .foregroundStyle(page == model.page ? Color.pine : .secondary)
                            .frame(height: 39).contentShape(.rect)
                            .overlay(alignment: .bottom) {
                                if page == model.page { Capsule().fill(Color.pine).frame(height: 2) }
                            }
                    }.buttonStyle(.plain)
                }
                Spacer()
            }
            Divider()
            if let issue = model.issues[folder.id] {
                Banner(notice: Notice(text: issue, error: true)).padding(.top, 10)
            }
            switch model.page {
            case .rules: rules
            case .preview: PreviewList(model: model)
            case .activity: ActivityList(entries: model.activity)
            }
        }.padding(.horizontal, 28).padding(.top, 42)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill").font(.system(size: 27)).foregroundStyle(Color.pine)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.callout).help(folder.path)
            }
            Spacer()
            Toggle(isOn: Binding(get: { isWatching }, set: { _ in model.toggleWatch() })) {
                Text(isWatching ? "Watching" : "Paused").foregroundStyle(isWatching ? Color.pine : .secondary)
            }.toggleStyle(.switch).controlSize(.small).disabled(!model.canPreview)
                .help("When on, new arrivals are moved automatically. Existing files require a preview.")
            Menu {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path, isDirectory: true)])
                }
                Button("Import Rules…") { model.importRules() }
                Button("Review File Access…") { model.requestFileSettings() }
                Divider()
                Button("Remove Folder…", role: .destructive) { model.removeFolder() }
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folder options")
        }.padding(.bottom, 18)
    }

    @ViewBuilder private var rules: some View {
        if folder.rules.isEmpty {
            EmptyPane(symbol: "list.bullet.rectangle", title: "Create your first rule",
                      message: "For example, move PDFs with “invoice” in the name into an Invoices folder inside \(folder.title).") {
                Button { model.newRule() } label: { Label("New Rule", systemImage: "plus") }
                    .buttonStyle(ActionStyle())
                Button("Import Rules…") { model.importRules() }.buttonStyle(ActionStyle(primary: false))
            }
        } else {
            HStack {
                Text("Rules run from top to bottom. First match wins.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { model.newRule() } label: { Label("New Rule", systemImage: "plus") }
                    .buttonStyle(ActionStyle(primary: false))
            }.padding(.vertical, 16)
            ScrollView {
                LazyVStack(spacing: 9) {
                    ForEach(Array(folder.rules.enumerated()), id: \.element.id) { index, rule in
                        RuleRow(model: model, rule: rule, index: index, total: folder.rules.count)
                    }
                }
            }
            Divider()
            HStack {
                Text(isWatching ? "New files move automatically." : "Watching is paused.")
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button { model.preview() } label: { Label("Preview Matches", systemImage: "eye") }
                    .buttonStyle(ActionStyle()).disabled(!model.canPreview).help("Preview matches (⌘R)")
            }.padding(.vertical, 16)
        }
    }
}

struct RuleRow: View {
    let model: Workspace
    let rule: Rule
    let index: Int
    let total: Int

    var body: some View {
        HStack(spacing: 13) {
            Text("\(index + 1)").font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.pine).frame(width: 28, height: 28)
                .background(Color.pine.opacity(0.09), in: .circle)
            Button { model.sheet = .editor(rule) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(rule.name).font(.system(size: 14, weight: .semibold))
                    let extensions = rule.extensions.map { "." + $0 }.joined(separator: ", ")
                    let contains = rule.contains.isEmpty ? "" : " · name contains “\(rule.contains)”"
                    Text(extensions + contains).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                        Image(systemName: "folder")
                        Text(rule.destination + "/" + rule.prefix + "{filename}").truncationMode(.middle)
                    }.foregroundStyle(Color.pine)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.6).help("Edit \(rule.name)")
            Toggle("Enable \(rule.name)", isOn: Binding(get: { rule.enabled }, set: { value in
                model.changeRules { $0[index].enabled = value }
            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            Menu {
                Button("Edit Rule…") { model.sheet = .editor(rule) }
                Button("Move Up") { model.changeRules { $0.swapAt(index, index - 1) } }.disabled(index == 0)
                Button("Move Down") { model.changeRules { $0.swapAt(index, index + 1) } }.disabled(index + 1 == total)
                Divider()
                Button("Delete Rule…", role: .destructive) {
                    if model.confirm("Delete \(rule.name)?", "Already moved files stay in place.", "Delete") {
                        model.changeRules { $0.remove(at: index) }
                    }
                }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton)
                .menuIndicator(.hidden).fixedSize().accessibilityLabel("Rule options")
        }.padding(15).background(Color.primary.opacity(0.024), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hairline))
    }
}

struct PreviewList: View {
    @Bindable var model: Workspace
    var body: some View {
        if let plans = model.plans, !plans.isEmpty {
            let movable = plans.filter { $0.blockedReason == nil }
            let count = model.selectedPlans.count
            HStack {
                Text("\(count) selected · \(plans.count - movable.count) blocked").foregroundStyle(.secondary)
                Spacer()
                Button(count > 0 ? "Deselect All" : "Select All") {
                    model.excluded = count > 0 ? Set(movable.map(\.id)) : []
                }.disabled(movable.isEmpty)
                Button("Refresh") { model.preview() }
            }.padding(.vertical, 14)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(plans) { plan in
                        HStack(spacing: 12) {
                            Toggle("Select \(plan.source.lastPathComponent)", isOn: Binding(
                                get: { plan.blockedReason == nil && !model.excluded.contains(plan.id) },
                                set: { if $0 { model.excluded.remove(plan.id) } else { model.excluded.insert(plan.id) } }
                            )).labelsHidden().disabled(plan.blockedReason != nil)
                            FileLine(source: plan.source.lastPathComponent, rule: plan.ruleName,
                                     target: plan.destination.deletingLastPathComponent().lastPathComponent + "/" + plan.destination.lastPathComponent,
                                     error: plan.blockedReason)
                        }.padding(.vertical, 11)
                        Divider()
                    }
                }
            }
            HStack {
                Text("Existing files are never replaced.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Move \(count) Selected") { model.applySelection() }.buttonStyle(ActionStyle())
                    .disabled(count == 0).help("Move selected files (⌘↩)")
            }.padding(.vertical, 16)
        } else if model.work == nil {
            let canRun = model.canPreview
            EmptyPane(symbol: "eye", title: !canRun ? "No enabled rules" : model.plans == nil ? "Preview files" : "No matches",
                      message: canRun ? "Only completed files directly inside this folder are checked. Adjust a rule or refresh the preview." : "Create or enable a rule, then preview its matches.") {
                Button("Show Rules") { model.select(model.selection) }.buttonStyle(ActionStyle(primary: false))
                if canRun { Button("Refresh") { model.preview() }.buttonStyle(ActionStyle()) }
            }
        } else { Spacer() }
    }
}

struct FileLine: View {
    let source: String
    let rule: String
    let target: String
    let error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(source).fontWeight(.medium).truncationMode(.middle).help(source)
                Spacer()
                Text(rule).font(.callout).foregroundStyle(.secondary).help(rule)
            }.lineLimit(1)
            Label(target, systemImage: "arrow.turn.down.right").foregroundStyle(Color.pine)
                .lineLimit(1).truncationMode(.middle).help(target)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ActivityList: View {
    let entries: [Activity]
    var body: some View {
        if entries.isEmpty {
            EmptyPane(symbol: "clock", title: "No moves yet",
                      message: "Moves and any errors for this folder will appear here. Previews stay out of the log.") {}
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        HStack(alignment: .top, spacing: 11) {
                            Image(systemName: entry.error == nil ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(entry.error == nil ? Color.pine : .orange)
                            FileLine(source: entry.source, rule: entry.ruleName, target: entry.destination, error: entry.error)
                            Text(entry.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 15)
                        Divider()
                    }
                }
            }
        }
    }
}
