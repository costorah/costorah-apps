import SwiftUI

struct KillView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmOn = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text(on ? "All agents are stopped" : "Protection is on")
                    .font(.largeTitle.weight(.semibold))
                Text(on
                     ? "Every connected laptop is refusing agent tool calls. Turning them back on needs your passkey."
                     : "One tap stops every agent on all your connected laptops. Stopping does not need a passkey.")
                    .foregroundStyle(Theme.quiet)
                Spacer()
                if on {
                    Button("Let agents run again") {
                        Task { await model.killOff() }
                    }
                    .buttonStyle(GoButton())
                    .disabled(model.busy)
                } else {
                    Button("Stop all agents now") { confirmOn = true }
                        .buttonStyle(GoButton())
                        .disabled(model.busy)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background((on ? Theme.orange.opacity(0.18) : Theme.ink).ignoresSafeArea())
            .navigationTitle("Kill switch")
            .confirmationDialog("Stop every AI agent on all your laptops now? Turning them back on needs your passkey.", isPresented: $confirmOn, titleVisibility: .visible) {
                Button("Stop all agents now", role: .destructive) {
                    Task { await model.killOn() }
                }
            }
        }
    }

    private var on: Bool { model.approvals?.kill?.on == true }
}
