import SwiftUI

struct UndoView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    Section {
                        Text("Files that agents deleted on your laptops in the last week. Pick the ones you want back. Only the names are listed, never what is in the files.")
                            .font(.footnote)
                            .foregroundStyle(Theme.quiet)
                            .listRowBackground(Color.clear)
                        if let why = model.undoError {
                            Notice(text: offlineText(since: model.undoRead, why: why))
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                    }
                    Section(header: Text(countTitle)) {
                        ForEach(files) { f in
                            undoRow(f).listRowBackground(Theme.panel)
                        }
                    }
                    if !free.isEmpty, textSize.isAccessibilitySize {
                        putBackButton
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                .scrollContentBackground(.hidden)
                if !free.isEmpty, !textSize.isAccessibilitySize { putBackButton.padding(16) }
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Deleted files")
            .toolbar {
                if free.count >= 2 {
                    Button(model.pickedUndo.count == free.count ? "Select none" : "Select all") {
                        if model.pickedUndo.count == free.count {
                            model.pickedUndo.removeAll()
                        } else {
                            model.pickedUndo = Set(free.map(\.key))
                        }
                    }
                }
            }
            .refreshable { await model.refreshPhone() }
        }
    }

    private var putBackButton: some View {
        ActionButton(putBackTitle) {
            await model.putBack(files.filter { model.pickedUndo.contains($0.key) })
        }
        .disabled(model.pickedUndo.isEmpty || model.undo?.can_approve != true)
    }

    private var files: [UndoFile] { model.undo?.files ?? [] }
    private var free: [UndoFile] { files.filter(\.isFree) }

    private var countTitle: String {
        if free.isEmpty { return "Nothing to put back" }
        return free.count == 1 ? "1 file can be put back" : "\(free.count) files can be put back"
    }

    private var putBackTitle: String {
        if model.undo?.can_approve != true { return "Add a passkey that can approve first" }
        let n = model.pickedUndo.count
        if n == 0 { return "Select files to put back" }
        return "Put \(n) \(n == 1 ? "file" : "files") back with passkey"
    }

    @ViewBuilder
    private func undoRow(_ f: UndoFile) -> some View {
        if f.isFree {
            let picked = model.pickedUndo.contains(f.key)
            Button {
                if picked { model.pickedUndo.remove(f.key) } else { model.pickedUndo.insert(f.key) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(picked ? Theme.go : Theme.quiet)
                    details(f)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(f.file), \(about(f))")
            .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        } else {
            AdaptiveRow {
                details(f)
            } trail: {
                stateChip(f)
            }
            .opacity(0.7)
        }
    }

    private func details(_ f: UndoFile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(f.file).font(.body.weight(.medium)).foregroundStyle(Theme.paper)
            Text(about(f)).font(.caption).foregroundStyle(Theme.quiet)
            if f.state == "failed", !f.why.isEmpty {
                Text(f.why).font(.caption).foregroundStyle(Theme.deny)
            }
        }
    }

    private func about(_ f: UndoFile) -> String {
        [f.project, f.agent, f.device, ago(f.ts)].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    @ViewBuilder
    private func stateChip(_ f: UndoFile) -> some View {
        switch f.state {
        case "asked":
            Text("Asked the laptop").font(.caption2).padding(6).background(Theme.orange.opacity(0.2)).clipShape(Capsule())
        case "back":
            Text("File is back").font(.caption2).padding(6).background(Theme.limeSoft).clipShape(Capsule())
        case "failed":
            Text("Not put back").font(.caption2).padding(6).background(Theme.deny.opacity(0.15)).clipShape(Capsule())
        default:
            EmptyView()
        }
    }
}
