import SwiftUI

@main
struct PerchRemoteApp: App {
    @StateObject private var model = RemoteModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RemoteView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .onChange(of: phase) { p in
                    if p == .active { model.start() } else if p == .background { model.stop() }
                }
                .onAppear { model.start() }
        }
    }
}
