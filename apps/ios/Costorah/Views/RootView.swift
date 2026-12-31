import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let toast = model.toast {
                Button { model.toast = nil } label: {
                    Text(toast)
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(model.toastIsError ? Theme.bannerError : Theme.banner)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Dismisses this message")
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Group {
                if model.me != nil {
                    MainTabs()
                        .fullScreenCover(isPresented: .constant(model.codesToSave != nil)) {
                            RecoveryCodesView(codes: model.codesToSave ?? [])
                        }
                } else if model.sessionCheck != .none {
                    ConnectingView()
                } else {
                    SignInView()
                }
            }
        }
        .background(Theme.ink.ignoresSafeArea())
        .tint(Theme.go)
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .alert("Get an alert when your laptop needs a decision?", isPresented: $model.explainAlerts) {
            Button("Allow alerts") { Task { await model.allowAlerts() } }
            Button("Not now", role: .cancel) { model.skipAlerts() }
        } message: {
            Text("Costorah can notify this phone even when the app is closed. The alert does not name files or the request. Approving still happens in the app with your passkey.")
        }
    }
}

struct MainTabs: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView(selection: $model.selectedTab) {
            ApprovalsView()
                .tabItem { Label("Approvals", systemImage: "tray") }
                .badge(model.approvals?.pending.count ?? 0)
                .tag(MainTab.approvals)
            UndoView()
                .tabItem { Label("Undo", systemImage: "arrow.uturn.backward") }
                .tag(MainTab.undo)
            KillView()
                .tabItem { Label("Stop", systemImage: "stop.circle") }
                .tag(MainTab.stop)
            AccountView()
                .tabItem { Label("Account", systemImage: "person") }
                .tag(MainTab.account)
        }
    }
}

/// Shown while this phone holds a session that the cloud has not answered for. Not the sign-in screen: the person is
/// still signed in, and the app keeps asking.
struct ConnectingView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if case .failed(let why) = model.sessionCheck {
                    Text("Can't reach the cloud").font(.largeTitle.weight(.semibold))
                    Text("You are still signed in on this phone. The app keeps trying \(model.originText) and opens as soon as it answers.")
                    Text(why).font(.footnote).foregroundStyle(Theme.quiet)
                    ActionButton("Try again now") { await model.refreshSession() }
                } else {
                    Text("Connecting").font(.largeTitle.weight(.semibold))
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Asking \(model.originText)").foregroundStyle(Theme.quiet)
                    }
                }
                Button("Sign out on this phone") { Task { await model.logout() } }
                    .buttonStyle(QuietButton())
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.ink.ignoresSafeArea())
    }
}
