import SwiftUI

struct KillView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmOn = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text(title)
                    .font(.largeTitle.weight(.semibold))
                Text(explanation)
                    .foregroundStyle(Theme.quiet)
                Spacer()
                if model.kill == .unknown {
                    Button("Check again") { Task { await model.refreshPhone() } }
                        .buttonStyle(PlainBlockButton())
                }
                if model.kill == .on {
                    Button("Let agents run again") {
                        Task { await model.killOff() }
                    }
                    .buttonStyle(GoButton())
                    .disabled(model.busy)
                } else {
                    Button("Stop all agents now") { confirmOn = true }
                        .buttonStyle(GoButton())
                        .disabled(model.stopping)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(background.ignoresSafeArea())
            .navigationTitle("Kill switch")
            .confirmationDialog("Stop every AI agent on all your laptops now? Turning them back on needs your passkey.", isPresented: $confirmOn, titleVisibility: .visible) {
                Button("Stop all agents now", role: .destructive) {
                    Task { await model.killOn() }
                }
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

    private var background: Color {
        model.kill == .on ? Theme.orange.opacity(0.18) : Theme.ink
    }
}
