import SwiftUI

struct AccountView: View {
    @EnvironmentObject var model: AppModel
    @State private var showOrigin = false
    @State private var originDraft = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Signed in") {
                    Text(model.me?.email ?? "")
                    Text(sessionsText).foregroundStyle(Theme.quiet)
                    Text("Cloud: \(model.originText)").font(.footnote).foregroundStyle(Theme.quiet)
                }
                if !model.recoveryCodes.isEmpty {
                    Section("Save your recovery codes") {
                        Text(model.recoveryCodes.joined(separator: "\n"))
                            .font(.system(.footnote, design: .monospaced))
                        Button("I have saved them") { model.recoveryCodes = [] }
                    }
                }
                Section("Passkeys") {
                    ForEach(model.me?.passkeys ?? []) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text(passkeySub(p)).font(.caption).foregroundStyle(Theme.quiet)
                            if let fp = p.fingerprint {
                                Text("fingerprint \(fp)").font(.caption.monospaced()).foregroundStyle(Theme.quiet)
                            }
                        }
                    }
                    Button("Add a passkey") { Task { await model.addPasskey() } }
                        .disabled(model.busy)
                }
                Section("Laptops") {
                    let devices = model.me?.devices ?? []
                    if devices.isEmpty {
                        Text("No laptops yet. On the laptop run aineb-agent login --server \(model.originText)")
                            .font(.footnote)
                            .foregroundStyle(Theme.quiet)
                    }
                    ForEach(devices) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name)
                            Text("\(d.platform) · \(seen(d))").font(.caption).foregroundStyle(Theme.quiet)
                            Text("key \(d.fingerprint)").font(.caption.monospaced()).foregroundStyle(Theme.quiet)
                        }
                    }
                }
                Section("Cloud origin") {
                    TextField("https://app.costorah.com", text: $originDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Save origin and sign out") {
                        Task {
                            await model.logout()
                            await model.applyOrigin(originDraft, persist: true)
                        }
                    }
                }
                Section {
                    Button("Sign out", role: .destructive) {
                        Task { await model.logout() }
                    }
                }
            }
            .navigationTitle("Account")
            .onAppear { originDraft = model.originText }
            .refreshable { await model.refreshSession() }
        }
    }

    private var sessionsText: String {
        let n = model.me?.sessions ?? 1
        if n > 1 { return "Signed in here and on \(n - 1) other session\(n > 2 ? "s" : "")." }
        return "Signed in on this phone only."
    }

    private func passkeySub(_ p: PasskeyInfo) -> String {
        var s = "added \(Date(timeIntervalSince1970: TimeInterval(p.created_at)).formatted(date: .abbreviated, time: .omitted))"
        if !p.can_approve { s += " · signs in only, cannot approve" }
        return s
    }

    private func seen(_ d: Laptop) -> String {
        guard let t = d.last_seen else { return "never seen" }
        if Date().timeIntervalSince1970 - TimeInterval(t) < 180 { return "online now" }
        return "last seen \(Date(timeIntervalSince1970: TimeInterval(t)).formatted())"
    }
}
