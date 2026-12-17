import SwiftUI

@main
struct CommandCenterApp: App {
    @State private var model = AppModel()
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase
    /// Only for the APNs token; everything else stays in SwiftUI.
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if HermesFixtures.enabled {
                // Share the normal view dependencies without restoring a real host.
                HermesFixtureRoot()
                    .environment(model)
                    .environment(model.store)
                    .environment(router)
            } else if UserDefaults.standard.bool(forKey: "UrielCallOnly") {
                // `-UrielCallOnly YES`: the voice call on its own, with no host, to check the call's audio.
                VoiceCallSheet(title: "Call check", subtitle: "CC", onTurn: { _ in nil }, onEnd: {})
            } else {
                app
            }
            #else
            app
            #endif
        }
    }

    private var app: some View {
        RootView()
            .environment(model)
            .environment(model.store)
            .environment(router)
            // System controls and menus use V3 ink. Individual selected
            // states opt into Brand.accent where that distinction matters.
            .tint(Brand.ink)
            .task {
                Busy.shared.install()
                await model.restore()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    Task { await model.resumeRealtime() }
                case .background:
                    model.suspendRealtime()
                case .inactive:
                    break
                @unknown default:
                    break
                }
            }
    }
}
