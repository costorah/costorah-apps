import SwiftUI
import UniformTypeIdentifiers

/// Full screen from the moment the codes exist until the person says they are saved. The cloud shows them only once.
struct RecoveryCodesView: View {
    @EnvironmentObject var model: AppModel
    let codes: [String]
    @State private var copied = false

    private var text: String { codes.joined(separator: "\n") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Save your recovery codes")
                    .font(.largeTitle.weight(.semibold))
                Text("If you lose your passkeys, one of these codes and an e-mail code get you back in. Each works once. They are shown only now, so keep them somewhere other than this phone.")
                    .foregroundStyle(Theme.quiet)
                Text(text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Button(copied ? "Copied for 10 minutes" : "Copy") {
                    UIPasteboard.general.setItems(
                        [[UTType.utf8PlainText.identifier: text]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)]
                    )
                    copied = true
                }
                .buttonStyle(PlainBlockButton())
                ShareLink("Share", item: text)
                    .buttonStyle(PlainBlockButton())
                Button("I have saved them") { Task { await model.confirmCodesSaved() } }
                    .buttonStyle(GoButton())
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.ink.ignoresSafeArea())
        .tint(Theme.go)
    }
}
