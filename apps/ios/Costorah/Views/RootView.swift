import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack(alignment: .top) {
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
            if let toast = model.toast {
                Text(toast)
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(model.toastIsError ? Theme.bannerError : Theme.banner)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 54)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .tint(Theme.go)
        .animation(.easeInOut(duration: 0.2), value: model.toast)
    }
}

struct MainTabs: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            ApprovalsView()
                .tabItem { Label("Approvals", systemImage: "tray") }
                .badge(model.approvals?.pending.count ?? 0)
            UndoView()
                .tabItem { Label("Undo", systemImage: "arrow.uturn.backward") }
            KillView()
                .tabItem { Label("Stop", systemImage: "stop.circle") }
            AccountView()
                .tabItem { Label("Account", systemImage: "person") }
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
                    Button("Try again now") { Task { await model.refreshSession() } }
                        .buttonStyle(GoButton())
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
