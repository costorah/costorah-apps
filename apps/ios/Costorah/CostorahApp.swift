import SwiftUI

@main
struct CostorahApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.start() }
                .onChange(of: scenePhase) { old, new in
                    if new == .background || old == .background { model.doubtPhoneState() }
                    if old == .background { Task { await model.refresh() } }
                }
        }
    }
}
