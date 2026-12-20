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
            case .activity: ActivityList(model: model)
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
            Menu {
                if isWatching {
                    Button("Pause Automatic Moves") { model.toggleWatch() }
                }
                Button("Auto-Move New Files Only") { model.toggleWatch(includingExisting: false) }
                    .disabled(isWatching && folder.includeExisting != true)
                Button("Auto-Move Existing & New Files") { model.toggleWatch(includingExisting: true) }
                    .disabled(isWatching && folder.includeExisting == true)
            } label: {
                Label(isWatching ? (folder.includeExisting == true ? "Auto · Existing & New" : "Auto · New Files") : "Start Auto-Move",
                      systemImage: isWatching ? "bolt.fill" : "play.fill")
            }.menuStyle(.borderedButton).fixedSize().disabled(!model.canWatch)
                .help("Choose whether to include existing files. Undo is available in Activity.")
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
            RuleStarters(model: model)
        } else {
            HStack {
                Text("First match wins, top to bottom.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                TemplateMenu(model: model)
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
                VStack(alignment: .leading, spacing: 3) {
                    Text(isWatching ? (folder.hasCleanup ? "Automatic cleanup is on" : "Auto-move is on") : "Auto-move is off")
                        .fontWeight(.medium).foregroundStyle(isWatching ? Color.pine : .primary)
                    Text(isWatching ? (folder.hasCleanup
                        ? (folder.includeExisting == true ? "Checks this folder every minute and on arrivals." : "Only new arrivals are checked as they age.")
                        : (folder.includeExisting == true ? "Matches run on start, on rule edits and as files arrive." : "Catches up after quitting. Pause to skip new arrivals."))
                        : "Choose Start Auto-Move to run enabled rules.")
                        .foregroundStyle(.secondary).font(.callout)
                }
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
                    Text(rule.filterSummary).foregroundStyle(.secondary).help(rule.filterSummary)
                    HStack(spacing: 6) {
                        Image(systemName: rule.ignore == true ? "shield" : rule.trash == true ? "trash" : "folder")

                        Text(rule.outputSummary).truncationMode(.middle).help(rule.outputSummary)
                    }.foregroundStyle(rule.trash == true ? Color.orange : Color.pine)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.6).help("Edit \(rule.name)")
            Toggle("Enable \(rule.name)", isOn: Binding(get: { rule.enabled }, set: { value in
                model.changeRules { $0[index].enabled = value }
            })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(rule.needsDestination == true)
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
        if let plans = model.plans, !model.unmatched.isEmpty {
            HStack {
                Picker("Preview results", selection: $model.showUnmatched) {
                    Text("Matches (\(plans.count))").tag(false)
                    Text("Unmatched (\(model.unmatched.count))").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Refresh") { model.preview() }.help("Check files again (⌘R)")
            }.padding(.top, 12)
        }
        if model.showUnmatched {
            Text("These files won’t move. Your selection in Matches is unchanged.")
                .font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.unmatched) { file in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(file.name)
                            Text(file.reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 11)
                        Divider()
                    }
                }
            }
        } else if let plans = model.plans, !plans.isEmpty {
            let movable = plans.filter { $0.blockedReason == nil }
            let count = model.selectedPlans.count
            HStack {
                Text("\(count) selected · \(plans.count - movable.count) blocked").foregroundStyle(.secondary)
                Spacer()
                Button(count > 0 ? "Deselect All" : "Select All") {
                    model.excluded = count > 0 ? Set(movable.map(\.id)) : []
                }.disabled(movable.isEmpty)
                if model.unmatched.isEmpty { Button("Refresh") { model.preview() } }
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
                                     target: plan.displayDestination,
                                     error: plan.blockedReason)
                        }.padding(.vertical, 11)
                        Divider()
                    }
                }
            }
            HStack {
                let trashCount = model.selectedPlans.filter(\.trash).count
                if trashCount > 0 {
                    Label("\(trashCount) selected for macOS Trash", systemImage: "trash")
                        .font(.callout).foregroundStyle(.orange)
                } else {
                    Text("Existing files are never replaced.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Move \(count) Selected") { model.applySelection() }.buttonStyle(ActionStyle())
                    .disabled(count == 0).help("Move selected files (⌘↩)")
            }.padding(.vertical, 16)
        } else if model.work == nil {
            let canRun = model.canPreview
            EmptyPane(symbol: "eye", title: !canRun ? "No enabled rules" : model.plans == nil ? "Preview files" : "No matches",
                      message: canRun ? "Only completed files directly inside this folder are checked. Adjust a rule or refresh the preview." : "Create or enable a rule, then preview its matches.") {
                Button("Show Rules") { model.select(model.selection) }.buttonStyle(ActionStyle(primary: false))
                if !model.unmatched.isEmpty {
                    Button("See Why Files Didn’t Match") { model.showUnmatched = true }.buttonStyle(ActionStyle())
                } else if canRun { Button("Refresh") { model.preview() }.buttonStyle(ActionStyle()) }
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

extension Rule {
    var filterSummary: String {
        var parts: [String] = []
        if let keepNewest { parts.append("Keep newest \(keepNewest)") }
        if !extensions.isEmpty { parts.append(extensions.map { "." + $0 }.joined(separator: ", ")) }
        let comparison = conditions?.nameOperator.rawValue ?? "contains"
        if !contains.isEmpty { parts.append("name \(comparison) “\(contains)”") }
        if let info = conditions?.summary, !info.isEmpty { parts.append(info) }
        return parts.joined(separator: " · ")
    }

    var outputSummary: String {
        if ignore == true { return "Keep in place · Skip later rules" }
        if trash == true { return "Move to macOS Trash" }
        if needsDestination == true { return "Edit to choose a destination" }
        return destinationLabel + "/" + (renamePattern ?? prefix + "{filename}")
    }
}

struct ActivityList: View {
    let model: Workspace
    @State private var filter = ActivityFilter()
    @State private var showFilters = false
    @State private var today = Date.now
    @FocusState private var searching: Bool

    private var filterTitle: String {
        let labels = [
            filter.period == .all ? nil : filter.period.rawValue,
            filter.outcome == .all ? nil : filter.outcome.rawValue,
            filter.trigger == .all ? nil : filter.trigger.rawValue,
            filter.ruleName
        ].compactMap { $0 }
        return labels.isEmpty ? "Filters" : labels.joined(separator: " · ")
    }

    private var filterOptions: some View {
        // Keep the selected name available if its last row ages out of the log.
        let names = Set(model.activity.map(\.ruleName) + [filter.ruleName].compactMap { $0 })
        return VStack(spacing: 14) {
            Form {
                Picker("Date", selection: $filter.period) {
                    ForEach(ActivityFilter.Period.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Outcome", selection: $filter.outcome) {
                    ForEach(ActivityFilter.Outcome.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Run", selection: $filter.trigger) {
                    ForEach(ActivityFilter.Trigger.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Rule", selection: $filter.ruleName) {
                    Text("All rules").tag(nil as String?)
                    ForEach(names.sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                }
            }.pickerStyle(.menu)
            HStack {
                Button("Clear Filters") { filter = ActivityFilter() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(filter == ActivityFilter())
                Spacer()
                Button("Done") { showFilters = false }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 264).padding(16)
            .onExitCommand { showFilters = false }
    }

    private var toolbar: some View {
        let count = model.latestBatch.count
        return HStack(spacing: 8) {
            Button { searching = true } label: {
                Label("Search Activity", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }.buttonStyle(.plain).keyboardShortcut("f").help("Search Activity (⌘F)")
            TextField("Filter files, destinations or rules", text: $filter.query)
                .textFieldStyle(.roundedBorder).focused($searching)
                .onExitCommand { searching = false }
            Button {
                searching = false
                showFilters.toggle()
            } label: {
                Label(filterTitle, systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: 160).fixedSize(horizontal: true, vertical: false)
            .keyboardShortcut("f", modifiers: [.command, .option])
            .help("\(filterTitle) · Filter by date, outcome, run or rule (⌥⌘F)")
            .popover(isPresented: $showFilters) { filterOptions }
            if filter != ActivityFilter() {
                Button { filter = ActivityFilter() } label: {
                    Label("Clear Filters", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                }.buttonStyle(.plain).keyboardShortcut("f", modifiers: [.command, .shift])
                    .help("Clear Filters (⇧⌘F)")
            }
            if count > 0 {
                Button(count > 1 ? "Undo Last Batch (\(count))" : "Undo Last Move") {
                    model.undoLast()
                }.fixedSize().help("Undo the latest reversible batch in this folder (⌘Z)")
            }
        }
        .padding(.vertical, 12)
        .onAppear { today = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: model.selection) { filter = ActivityFilter() }
        .onDisappear { filter = ActivityFilter() }
    }

    var body: some View {
        let activity = model.activity
        if activity.isEmpty {
            EmptyPane(symbol: "clock", title: "No moves yet",
                      message: "Moves and errors for this folder will appear here. Undo a move here or press ⌘Z for the last batch.") {}
        } else {
            let entries = filter.results(in: activity, now: today)
            toolbar
            if entries.isEmpty {
                EmptyPane(symbol: "magnifyingglass", title: "No matching activity", message: "Try a different file name or filter.") {
                    Button("Clear Filters") { filter = ActivityFilter() }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            HStack(alignment: .top, spacing: 11) {
                                let problem = entry.error ?? entry.undoError
                                let undone = entry.undoneAt != nil
                                Image(systemName: undone ? "arrow.uturn.backward.circle.fill" :
                                    problem == nil ? "checkmark.circle.fill" : "exclamationmark.circle")
                                    .foregroundStyle(problem == nil ? Color.pine : .orange)
                                VStack(alignment: .leading, spacing: 5) {
                                    FileLine(source: entry.source, rule: entry.ruleName,
                                             target: entry.destination, error: problem)
                                    HStack {
                                        Text(undone ? "Restored" : entry.automatic == true ? "Automatic" :
                                                entry.automatic == false ? "Manual" : "Earlier version")
                                        Text(entry.undoneAt ?? entry.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                                        if !model.canRestore(entry) && !undone && problem == nil { Text("· Undo unavailable") }
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                                if model.canRestore(entry) {
                                    Button("Undo") { model.undo([entry]) }
                                        .help("Restore \(entry.source) to the original folder")
                                        .accessibilityLabel("Undo move of \(entry.source)")
                                }
                            }.padding(.vertical, 14)
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
