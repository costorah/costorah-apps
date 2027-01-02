import SwiftUI

struct SignInView: View {
    @EnvironmentObject var model: AppModel
    @State private var email = ""
    @State private var invite = ""
    @State private var code = ""
    @State private var awaitingCode = false
    @State private var recovering = false
    @State private var recEmail = ""
    @State private var recCode = ""
    @State private var recRecovery = ""
    @State private var recKeep = false
    @State private var showOrigin = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    originRow
                    if recovering {
                        recoverForm
                    } else if awaitingCode {
                        codeForm
                    } else {
                        signInForm
                    }
                    Text("Your prompts, files and logs stay on your laptop. This app talks only to the cloud origin you set.")
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                }
                .padding(20)
            }
            .background(Theme.ink.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Costorah")
                .font(.largeTitle.weight(.semibold))
            Text("Sign in with a passkey. There is no password.")
                .foregroundStyle(Theme.quiet)
        }
    }

    private var originRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(showOrigin ? "Hide cloud origin" : "Cloud origin: \(model.originText)") {
                showOrigin.toggle()
            }
            .font(.footnote)
            if showOrigin {
                TextField("https://app.costorah.com", text: $model.originText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(12)
                    .background(Theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Button("Use this origin") {
                    Task {
                        await model.applyOrigin(model.originText, persist: true)
                        await model.loadSignupMode()
                    }
                }
                .buttonStyle(QuietButton())
            }
        }
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeled("E-mail") {
                TextField("you@example.com", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            if model.signupMode == "invite" {
                labeled("Invite code (for a new account)") {
                    TextField("CST-XXXX-XXXX-XXXX", text: $invite)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }
            }
            Button {
                Task { await model.signIn(email: email) }
            } label: {
                Label("Sign in with passkey", systemImage: "key")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GoButton())
            .disabled(email.isEmpty || model.busy)

            if model.signupMode != "closed" {
                Button("Create an account") {
                    Task {
                        if await model.signUpSendCode(email: email, invite: invite) { awaitingCode = true }
                    }
                }
                .buttonStyle(PlainBlockButton())
                .disabled(email.isEmpty || model.busy)
                setupNotice
            }

            Button("Lost your passkey?") { switchTo(recovering: true) }
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
                .frame(maxWidth: .infinity)
        }
    }

    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("We sent a 6-digit code to \(email).")
            labeled("Code") {
                TextField("123456", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
            }
            Button("Create my passkey") {
                Task { await model.signUpFinish(email: email, code: code, invite: invite) }
            }
            .buttonStyle(GoButton())
            .disabled(code.isEmpty || model.busy)
            setupNotice
            Button("Back to sign in") { switchTo() }
                .buttonStyle(QuietButton())
        }
    }

    private var recoverForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recover with a recovery code and a code we e-mail you. Then you make a new passkey.")
                .foregroundStyle(Theme.quiet)
            labeled("E-mail") {
                TextField("you@example.com", text: $recEmail)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
            }
            Button("Send me an e-mail code") {
                Task { await model.recoverSend(email: recEmail) }
            }
            .buttonStyle(PlainBlockButton())
            setupNotice
            labeled("Code from the e-mail") {
                TextField("123456", text: $recCode).keyboardType(.numberPad)
            }
            labeled("Recovery code") {
                TextField("XXXX-XXXX-XXXX-XXXX", text: $recRecovery)
                    .textInputAutocapitalization(.characters)
            }
            Toggle("Keep my old passkeys", isOn: $recKeep)
            Button("Make a new passkey") {
                Task { await model.recoverFinish(email: recEmail, code: recCode, recovery: recRecovery, keep: recKeep) }
            }
            .buttonStyle(GoButton())
            .disabled(model.busy)
            Button("Back to sign in") { switchTo() }
                .buttonStyle(QuietButton())
        }
    }

    private func switchTo(recovering: Bool = false) {
        model.clearSetupProblem()
        awaitingCode = false
        self.recovering = recovering
    }

    @ViewBuilder
    private var setupNotice: some View {
        if let problem = model.setupProblem {
            Text(problem)
                .font(.footnote)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.orange.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func labeled(_ title: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(Theme.quiet)
            field()
                .padding(12)
                .background(Theme.panel)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct GoButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(Theme.go.opacity(configuration.isPressed ? 0.8 : 1))
            .foregroundStyle(Theme.onGo)
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

struct PlainBlockButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Theme.panel)
            .foregroundStyle(Theme.paper)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .foregroundStyle(Theme.quiet)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
