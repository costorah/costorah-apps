import SwiftUI

struct ApprovalsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("When an agent asks for a risky step and you are away from the laptop, it waits here for your OK.")
                        .foregroundStyle(Theme.quiet)
                    if model.approvals?.can_approve == false {
                        Text("Your passkeys cannot sign approvals (only P-256 and Ed25519 passkeys can). Add a passkey on this phone.")
                            .font(.footnote)
                            .padding(12)
                            .background(Theme.orange.opacity(0.15))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    pendingSection
                    undoCards
                    if model.approvals != nil { historySection }
                }
                .padding(16)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Approvals")
            .refreshable { await model.refreshPhone() }
        }
    }

    private var pendingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Waiting for you").font(.title3.weight(.medium))
            let pending = model.approvals?.pending ?? []
            if let why = model.approvalsError {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Can't read your requests").font(.headline)
                    Text("Something may be waiting that this app cannot see. It keeps trying. (\(why))")
                        .font(.footnote)
                    Button("Try again now") { Task { await model.refreshPhone() } }
                        .buttonStyle(PlainBlockButton())
                }
                .padding(14)
                .background(Theme.orange.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 18))
            } else if model.approvals == nil {
                Text("Asking the cloud what is waiting.").foregroundStyle(Theme.quiet)
            } else if pending.isEmpty {
                Text("Nothing is waiting. When a laptop asks, the request appears here within seconds.")
                    .foregroundStyle(Theme.quiet)
            }
            ForEach(pending) { p in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(p.device) wants to run \(p.tool)").font(.headline)
                        Spacer()
                        Text(ago(p.created_at)).font(.caption).foregroundStyle(Theme.quiet)
                    }
                    Text(p.summary)
                        .font(.system(.footnote, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Button("Approve with passkey") {
                            Task { await model.answer(p, decision: "approve") }
                        }
                        .buttonStyle(GoButton())
                        .disabled(model.approvals?.can_approve != true || model.busy)
                        Button("Deny") {
                            Task { await model.answer(p, decision: "deny") }
                        }
                        .buttonStyle(PlainBlockButton())
                        .disabled(model.busy)
                    }
                }
                .padding(14)
                .background(Theme.panel)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    private var undoCards: some View {
        let groups = undoGroups
        return Group {
            if !groups.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Deleted files").font(.title3.weight(.medium))
                    Text("Agents deleted these in the last day. Do you want them back?")
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                        undoCard(g)
                    }
                }
            }
        }
    }

    private var undoGroups: [[UndoFile]] {
        guard let undo = model.undo else { return [] }
        var map: [String: [UndoFile]] = [:]
        var order: [String] = []
        for f in undo.files {
            if undo.now - f.ts > 86400 { continue }
            if f.state == "back" { continue }
            if model.keptUndo.contains(f.key) { continue }
            if !(f.isFree || f.state == "asked") { continue }
            let k = "\(f.device_id)|\(f.project)|\(f.agent)"
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(f)
        }
        return order.compactMap { map[$0] }
    }

    private func undoCard(_ g: [UndoFile]) -> some View {
        let free = g.filter(\.isFree)
        let names = g.prefix(8).map { ($0.project.isEmpty ? "" : $0.project + ": ") + $0.file }.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\((g[0].agent.isEmpty ? "An agent" : g[0].agent)) deleted \(g.count == 1 ? "a file" : "\(g.count) files") on \(g[0].device)")
                    .font(.headline)
                Spacer()
                Text(ago(g[0].ts)).font(.caption).foregroundStyle(Theme.quiet)
            }
            Text(names + (g.count > 8 ? "\nand \(g.count - 8) more" : ""))
                .font(.system(.footnote, design: .monospaced))
            if let failed = g.first(where: { $0.state == "failed" && !$0.why.isEmpty }) {
                Text("Not put back: \(failed.why)").font(.footnote).foregroundStyle(Theme.quiet)
            }
            if !free.isEmpty {
                HStack {
                    Button("Put back with passkey") {
                        Task { await model.putBack(free) }
                    }
                    .buttonStyle(GoButton())
                    .disabled(model.undo?.can_approve != true || model.busy)
                    Button("Keep deleted") { model.keepDeleted(free) }
                        .buttonStyle(PlainBlockButton())
                }
            } else {
                Text("Asked the laptop").font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.orange.opacity(0.2)).clipShape(Capsule())
            }
        }
        .padding(14)
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent requests").font(.title3.weight(.medium))
            let history = model.approvals?.history ?? []
            if history.isEmpty {
                Text("No requests yet.").foregroundStyle(Theme.quiet)
            }
            ForEach(history) { p in
                HStack {
                    Text("\(p.device) · \(p.tool)")
                    Spacer()
                    Text(statusLabel(p.status)).font(.caption)
                    Text(Date(timeIntervalSince1970: TimeInterval(p.created_at)).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(Theme.quiet)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(14)
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}
