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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if let problem = model.originProblem { Notice(text: problem) }
                    if recovering {
                        recoverForm
                    } else if awaitingCode {
                        codeForm
                    } else {
                        signInForm
                    }
                    Text("Your prompts, files and logs stay on your laptop. This app only asks you to approve or deny.")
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

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            InputField(title: "E-mail", placeholder: "you@example.com", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
            if model.signupMode == "invite" {
                InputField(title: "Invite code (for a new account)", placeholder: "CST-XXXX-XXXX-XXXX", text: $invite)
                    .textInputAutocapitalization(.characters)
            }
            ActionButton("Sign in with passkey", systemImage: "key") {
                await model.signIn(email: email)
            }
            .disabled(email.isEmpty)

            if model.signupMode != "closed" {
                ActionButton("Create an account", kind: .plain) { await sendCode() }
                    .disabled(email.isEmpty || model.signupMode == nil)
                setupNotice
            }

            Button("Lost your passkey?") { switchTo(recovering: true) }
                .buttonStyle(QuietButton())
                .frame(maxWidth: .infinity)
        }
    }

    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.codeAccepted {
                Text("Your code was accepted for \(email). Make the passkey within a few minutes to finish.")
            } else {
                Text("Enter the 6-digit code we sent to \(email).")
                InputField(title: "Code", placeholder: "123456", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
            }
            ActionButton("Create my passkey") {
                await model.signUpFinish(email: email, code: code, invite: invite)
            }
            .disabled(code.isEmpty && !model.codeAccepted)
            if !model.codeAccepted {
                ActionButton("Send a new code", kind: .plain) { await sendCode() }
            }
            setupNotice
            Button("Back to sign in") { switchTo() }
                .buttonStyle(QuietButton())
        }
        .onChange(of: model.codeAccepted) { _, accepted in
            if accepted { code = "" }
        }
    }

    private var recoverForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.codeAccepted {
                Text("Your codes were accepted for \(recEmail). Make the passkey within a few minutes to finish.")
            } else {
                Text("Recover with a recovery code and a code we e-mail you. Then you make a new passkey.")
                    .foregroundStyle(Theme.quiet)
                InputField(title: "E-mail", placeholder: "you@example.com", text: $recEmail)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                ActionButton("Send me an e-mail code", kind: .plain) {
                    recCode = ""
                    await model.recoverSend(email: recEmail)
                }
                .disabled(recEmail.isEmpty)
                InputField(title: "Code from the e-mail", placeholder: "123456", text: $recCode)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                InputField(title: "Recovery code", placeholder: "XXXX-XXXX-XXXX-XXXX", text: $recRecovery)
                    .textInputAutocapitalization(.characters)
            }
            setupNotice
            Toggle("Keep my old passkeys", isOn: $recKeep)
            ActionButton("Make a new passkey") {
                await model.recoverFinish(email: recEmail, code: recCode, recovery: recRecovery, keep: recKeep)
            }
            .disabled((recEmail.isEmpty || recCode.isEmpty || recRecovery.isEmpty) && !model.codeAccepted)
            Button("Back to sign in") { switchTo() }
                .buttonStyle(QuietButton())
        }
        .onChange(of: model.codeAccepted) { _, accepted in
            if accepted { recCode = ""; recRecovery = "" }
        }
    }

    private func sendCode() async {
        guard await model.signUpSendCode(email: email, invite: invite) else { return }
        code = ""
        awaitingCode = true
    }

    private func switchTo(recovering: Bool = false) {
        model.leaveSetup()
        code = ""
        recCode = ""
        recRecovery = ""
        awaitingCode = false
        self.recovering = recovering
    }

    @ViewBuilder
    private var setupNotice: some View {
        if let problem = model.setupProblem { Notice(text: problem) }
    }
}
