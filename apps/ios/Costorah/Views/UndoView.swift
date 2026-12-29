import SwiftUI

struct UndoView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    Section {
                        Text("Files that agents deleted on your laptops in the last week. Pick the ones you want back. Only the names are listed, never what is in the files.")
                            .font(.footnote)
                            .foregroundStyle(Theme.quiet)
                            .listRowBackground(Color.clear)
                    }
                    Section(header: Text(countTitle)) {
                        ForEach(files) { f in
                            undoRow(f)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                if !free.isEmpty {
                    Button(putBackTitle) {
                        let chosen = files.filter { model.pickedUndo.contains($0.key) }
                        Task { await model.putBack(chosen) }
                    }
                    .buttonStyle(GoButton())
                    .disabled(model.pickedUndo.isEmpty || model.undo?.can_approve != true || model.busy)
                    .padding(16)
                }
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

    private func undoRow(_ f: UndoFile) -> some View {
        HStack(alignment: .top) {
            if f.isFree {
                Button {
                    if model.pickedUndo.contains(f.key) { model.pickedUndo.remove(f.key) }
                    else { model.pickedUndo.insert(f.key) }
                } label: {
                    Image(systemName: model.pickedUndo.contains(f.key) ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(f.file).font(.body.weight(.medium))
                Text([f.project, f.agent, f.device, ago(f.ts)].filter { !$0.isEmpty }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                if f.state == "failed", !f.why.isEmpty {
                    Text(f.why).font(.caption).foregroundStyle(Theme.deny)
                }
            }
            Spacer()
            stateChip(f)
        }
        .opacity(f.isFree ? 1 : 0.7)
    }

    @ViewBuilder
    private func stateChip(_ f: UndoFile) -> some View {
        switch f.state {
        case "asked":
            Text("Asked the laptop").font(.caption2).padding(6).background(Theme.orange.opacity(0.2)).clipShape(Capsule())
        case "back":
            Text("File is back").font(.caption2).padding(6).background(Theme.lime.opacity(0.5)).clipShape(Capsule())
        case "failed":
            Text("Not put back").font(.caption2).padding(6).background(Theme.deny.opacity(0.15)).clipShape(Capsule())
        default:
            EmptyView()
        }
    }
}
