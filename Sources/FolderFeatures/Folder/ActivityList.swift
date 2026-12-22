import SharedUI
import RuleCore
import SwiftUI

struct ActivityList: View {
    let model: FolderScreen

    var body: some View {
        let activity = model.activityModel.rows
        VStack(spacing: 0) {
            if activity.isEmpty {
                EmptyPane(symbol: "clock", title: "No moves yet",
                          message: "Moves and errors for this folder will appear here. Undo a move here or press ⌘Z for the last batch.") {}
            } else {
                ActivityHistory(model: model, activity: activity, undoCount: model.activityModel.latestBatch.count)
            }
        }
    }
}

private struct ActivityHistory: View {
    let model: FolderScreen
    let activity: [Activity]
    let undoCount: Int

    @State private var today = Date.now

    var body: some View {
        let entries = model.activityModel.filter.results(in: activity, now: today)
        let filter = Binding(get: { model.activityModel.filter }, set: { model.activityModel.setFilter($0) })
        ActivityToolbar(activity: activity, undoCount: undoCount, undoLast: { model.send(.undoLast) }, filter: filter)
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        if entries.isEmpty {
            EmptyPane(symbol: "magnifyingglass", title: "No matching activity", message: "Try a different file name or filter.") {
                Button("Clear Filters") { model.activityModel.setFilter(ActivityFilter()) }
            }
        } else {
            FileList(items: entries) { entry in
                ActivityRow(entry: entry, canRestore: model.activityModel.canRestore(entry)) { model.send(.undo(entry)) }
            }
        }
    }
}

private struct ActivityToolbar: View {
    let activity: [Activity]
    let undoCount: Int
    let undoLast: () -> Void

    @Binding var filter: ActivityFilter
    @State private var showFilters = false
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

    var body: some View {
        let title = filterTitle
        HStack(spacing: 8) {
            Button { searching = true } label: {
                Label("Search Activity", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }.buttonStyle(.plain).keyboardShortcut("f").help("Search Activity (⌘F)")
            TextField("Filter files, destinations or rules", text: $filter.query)
                .textFieldStyle(.roundedBorder).focused($searching)
                .onExitCommand { searching = false }
            Button(action: toggleFilters) {
                Label(title, systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: 160).fixedSize(horizontal: true, vertical: false)
            .keyboardShortcut("f", modifiers: [.command, .option])
            .help("\(title) · Filter by date, outcome, run or rule (⌥⌘F)")
            .popover(isPresented: $showFilters) { FilterOptions(activity: activity, filter: $filter) }
            if filter != ActivityFilter() {
                Button { filter = ActivityFilter() } label: {
                    Label("Clear Filters", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                }.buttonStyle(.plain).keyboardShortcut("f", modifiers: [.command, .shift])
                    .help("Clear Filters (⇧⌘F)")
            }
            if undoCount > 0 {
                Button(undoCount > 1 ? "Undo Last Batch (\(undoCount))" : "Undo Last Move", action: undoLast)
                    .fixedSize().help("Undo the latest reversible batch in this folder (⌘Z)")
            }
        }.padding(.vertical, 12)
    }

    private func toggleFilters() {
        searching = false
        showFilters.toggle()
    }
}

private struct FilterOptions: View {
    @Environment(\.dismiss) private var dismiss

    let activity: [Activity]
    @Binding var filter: ActivityFilter

    private var ruleNames: [String] {
        var names = Set(activity.lazy.map(\.ruleName))
        // Keep the selected name available if its last row ages out of the log.
        if let selected = filter.ruleName { names.insert(selected) }
        return names.sorted()
    }

    var body: some View {
        VStack(spacing: 14) {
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
                    ForEach(ruleNames, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }.pickerStyle(.menu)
            HStack {
                Button("Clear Filters") { filter = ActivityFilter() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(filter == ActivityFilter())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 264).padding(16)
            .onExitCommand { dismiss() }
    }
}

private struct ActivityRow: View {
    let entry: Activity
    let canRestore: Bool
    let undo: () -> Void

    private var problem: String? { entry.error ?? entry.undoError }

    private var symbol: String {
        if entry.undoneAt != nil { return "arrow.uturn.backward.circle.fill" }
        return problem == nil ? "checkmark.circle.fill" : "exclamationmark.circle"
    }

    private var status: String {
        if entry.undoneAt != nil { return "Restored" }
        guard let automatic = entry.automatic else { return "Earlier version" }
        return automatic ? "Automatic" : "Manual"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol).foregroundStyle(problem == nil ? Color.pine : .orange)
            VStack(alignment: .leading, spacing: 5) {
                FileLine(source: entry.source, rule: entry.ruleName, target: entry.destination, error: problem)
                HStack {
                    Text(status)
                    Text(entry.undoneAt ?? entry.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    if !canRestore && entry.undoneAt == nil && problem == nil { Text("· Undo unavailable") }
                }.font(.caption).foregroundStyle(.secondary)
            }
            if canRestore {
                Button("Undo", action: undo).help("Restore \(entry.source) to the original folder")
                    .accessibilityLabel("Undo move of \(entry.source)")
            }
        }.padding(.vertical, 14)
    }
}
