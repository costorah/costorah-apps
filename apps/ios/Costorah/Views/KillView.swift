import SwiftUI

struct KillView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmOn = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(title)
                        .font(.largeTitle.weight(.semibold))
                    Text(explanation)
                        .foregroundStyle(Theme.quiet)
                    if model.kill == .unknown {
                        ActionButton("Check again", kind: .plain, waits: false) { await model.refreshPhone() }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom) {
                Group {
                    if model.kill == .on {
                        ActionButton("Let agents run again") { await model.killOff() }
                    } else {
                        Button { confirmOn = true } label: {
                            HStack(spacing: 8) {
                                if model.stopping { ProgressView().tint(Theme.onGo) }
                                Text("Stop all agents now")
                            }
                        }
                        .buttonStyle(GoButton())
                        .disabled(model.stopping)
                    }
                }
                .padding(20)
                .background(background)
            }
            .background(background.ignoresSafeArea())
            .navigationTitle("Kill switch")
            .alert("Stop every AI agent on all your laptops now?", isPresented: $confirmOn) {
                Button("Cancel", role: .cancel) {}
                Button("Stop all agents now", role: .destructive) { Task { await model.killOn() } }
            } message: {
                Text("Turning them back on needs your passkey.")
            }
        }
    }

    private var title: String {
        switch model.kill {
        case .on: return "All agents are stopped"
        case .off: return "Protection is on"
        case .checking: return "Checking the kill switch"
        case .unknown: return "Can't read the kill switch"
        }
    }

    private var explanation: String {
        switch model.kill {
        case .on:
            return "Every connected laptop is refusing agent tool calls. Turning them back on needs your passkey."
        case .off:
            return "One tap stops every agent on all your connected laptops. Stopping does not need a passkey."
        case .checking:
            return "Asking the cloud whether your agents are stopped. You can stop them now without waiting."
        case .unknown:
            return "The cloud did not say whether your agents are stopped, so this app does not know. You can still tell it to stop them. That does not need a passkey."
        }
    }

    private var background: some View {
        Theme.ink.overlay(model.kill == .on ? Theme.orange.opacity(0.18) : .clear)
    }
}
