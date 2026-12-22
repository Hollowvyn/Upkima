import SharedUI
import SwiftUI

struct Palette: View {
    let model: AppSession

    var body: some View {
        VStack(spacing: 0) {
            CommandSearch(model: model)
            Divider()
            CommandResults(model: model, choices: model.commandChoices)
            Divider()
            HStack { Text("↑ ↓   Navigate"); Spacer(); Text("↩   Run command") }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 11)
        }.frame(width: 535)
            .background(Color.canvas, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.hairline))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
    }
}

private struct CommandSearch: View {
    let model: AppSession
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search commands, rules and folders", text: Binding(
                get: { model.search },
                set: { model.searchCommands($0) }
            ))
                .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                .accessibilityIdentifier("command-search")
            KeyHint("esc")
        }.padding(18)
            .onAppear { focused = true }
    }
}

private struct CommandResults: View {
    let model: AppSession
    let choices: [Command]

    var body: some View {
        let commands = model.matchingCommands(in: choices)
        ScrollViewReader { proxy in
            if let first = commands.first {
                let selected = model.selectedCommandID ?? first.id
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(commands) { item in
                            Button { model.runCommand(id: item.id) } label: {
                                CommandLabel(item: item, selected: item.id == selected)
                            }.buttonStyle(.plain)
                        }
                    }.padding(8)
                }.frame(height: CGFloat(min(7, commands.count) * 38 + 16))
                    .onChange(of: selected) { proxy.scrollTo(selected) }
                    .onChange(of: model.search, initial: true) {
                        // Keep the highlighted action if live watcher updates reorder the list.
                        model.highlightFirst(first.id)
                        proxy.scrollTo(selected, anchor: .top)
                    }
            } else {
                Text("No commands found. Try “folder” or “settings”.").foregroundStyle(.secondary).padding(26)
            }
        }
    }
}

private struct CommandLabel: View {
    let item: Command
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol).frame(width: 20).foregroundStyle(Color.pine)
            Text(item.title).lineLimit(1)
            Text(item.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            if !item.shortcut.isEmpty { KeyHint(item.shortcut) }
        }.padding(.horizontal, 10).frame(height: 36).contentShape(.rect)
            .background(selected ? Color.pine.opacity(0.12) : .clear, in: .rect(cornerRadius: 7))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
