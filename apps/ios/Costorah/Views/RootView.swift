import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if model.me == nil {
                    SignInView()
                } else {
                    MainTabs()
                }
            }
            if let toast = model.toast {
                Text(toast)
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(model.toastIsError ? Theme.deny : Theme.coal)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 54)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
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
        .tint(Theme.coal)
    }
}
