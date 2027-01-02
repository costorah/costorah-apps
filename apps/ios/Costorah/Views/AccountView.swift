import SwiftUI

struct AccountView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmNewCodes = false
    #if DEBUG
    @State private var originDraft = ""
    #endif

    var body: some View {
        NavigationStack {
            List {
                if let why = model.accountError {
                    Notice(text: offlineText(since: model.accountRead, why: why))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                Section("Signed in") {
                    Text(model.me?.email ?? "")
                    Text(sessionsText).foregroundStyle(Theme.quiet)
                    #if DEBUG
                    Text("Cloud: \(model.originText)").font(.footnote).foregroundStyle(Theme.quiet)
                    #endif
                }
                .listRowBackground(Theme.panel)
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
                .listRowBackground(Theme.panel)
                Section("Recovery codes") {
                    Text(codesLeft)
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                    Button("Make new codes") { confirmNewCodes = true }
                        .disabled(model.busy)
                        .alert("Make new recovery codes?", isPresented: $confirmNewCodes) {
                            Button("Cancel", role: .cancel) {}
                            Button("Make new codes") { Task { await model.makeNewCodes() } }
                        } message: {
                            Text("The old ones stop working.")
                        }
                }
                .listRowBackground(Theme.panel)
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
                .listRowBackground(Theme.panel)
                #if DEBUG
                Section("Cloud origin") {
                    Text("Debug builds only. Normal builds always use https://app.costorah.com.")
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                    TextField("https://app.costorah.com", text: $originDraft)
                        .accessibilityLabel("Cloud origin")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Save origin and sign out") {
                        Task { await model.applyOrigin(originDraft, persist: true) }
                    }
                    .disabled(originDraft == model.originText || model.busy)
                }
                .listRowBackground(Theme.panel)
                #endif
                Section {
                    Button("Sign out", role: .destructive) {
                        Task { await model.logout() }
                    }
                }
                .listRowBackground(Theme.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.ink.ignoresSafeArea())
            .navigationTitle("Account")
            .toolbar { if model.busy { ProgressView() } }
            .onAppear {
                #if DEBUG
                originDraft = model.originText
                #endif
            }
            .task {
                while !Task.isCancelled {
                    await model.refreshAccount()
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                }
            }
            .refreshable { await model.refreshAccount() }
        }
    }

    private var codesLeft: String {
        guard let r = model.recovery else { return "With a recovery code you get back in if you lose your passkeys." }
        if r.left == 0 { return "No recovery codes left. Make new ones now, so you can get back in if you lose your passkeys." }
        return "\(r.left) of \(r.total) codes left. With one you get back in if you lose your passkeys."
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
        if model.accountError == nil, Date().timeIntervalSince1970 - TimeInterval(t) < 180 { return "online now" }
        return "last seen \(Date(timeIntervalSince1970: TimeInterval(t)).formatted())"
    }
}
