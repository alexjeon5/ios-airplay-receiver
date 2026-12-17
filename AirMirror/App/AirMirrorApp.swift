import SwiftUI

@main
struct AirMirrorApp: App {
    @StateObject private var model = ReceiverModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppSettings.registerDefaults()
        let info = Bundle.main.infoDictionary
        AMLog.shared.log("AirMirror \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?")) on \(UIDevice.current.model) iPadOS \(UIDevice.current.systemVersion)", level: .info)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
        .onChange(of: scenePhase) { _, phase in
            // receiving works only while the app is on screen: iOS suspends a
            // background app, so the server is stopped and restarted cleanly
            switch phase {
            case .active: model.start()
            case .background: model.stop()
            default: break
            }
        }
    }
}
