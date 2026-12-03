import SwiftUI
import UIKit

/// Lets iOS wake the app to finish model downloads that kept going after it was closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ModelManager.sessionID else { completionHandler(); return }
        MainActor.assumeIsolated {
            ModelManager.backgroundCompletion = completionHandler
            _ = ModelManager.shared // reconnects to the download session
        }
    }
}

@main
struct EmberApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = DataStore()
    @StateObject private var models = ModelManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(models)
                .tint(Theme.scarlet)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { store.flush() }
                    if phase == .active { models.refresh() }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var models: ModelManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlocked = false
    @State private var tab = 0
    @ObservedObject private var updater = AppUpdater.shared

    private var showChats: Bool { unlocked || store.settings.unlockCode.isEmpty }

    var body: some View {
        ZStack {
            if showChats {
                TabView(selection: $tab) {
                    CharacterListView(openModels: { tab = 1 }, openSettings: { tab = 2 }, lock: {
                        withAnimation(.easeInOut(duration: 0.45)) { unlocked = false }
                    })
                        .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right.fill") }
                        .glassTabBar()
                        .tag(0)
                    ModelsView()
                        .tabItem { Label("Models", systemImage: "cpu") }
                        .glassTabBar()
                        .tag(1)
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                        .badge(updater.updateAvailable ? 1 : 0)
                        .glassTabBar()
                        .tag(2)
                }
                .preferredColorScheme(.dark)
                .font(store.settings.appFont.font(.body))
                .transition(.blurFade)
                .zIndex(1)
            } else {
                CalculatorView(code: store.settings.unlockCode) {
                    // Calculator blurs away while the chats come into focus.
                    withAnimation(.easeInOut(duration: 0.55)) { unlocked = true }
                }
                .transition(.blurFade)
                .zIndex(0)
            }
            // Covers the chats in the app switcher and when the app isn't in front.
            if showChats && scenePhase != .active && !store.settings.unlockCode.isEmpty {
                CalculatorView(code: "", onUnlock: {}).allowsHitTesting(false)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Instant (no animation) so nothing private is visible while leaving.
            if phase == .background { unlocked = false }
        }
        .onReceive(models.$lastInstalled) { name in
            // A download finished (maybe while the app was closed): switch to it in Chai style.
            guard let name, models.url(for: name) != nil else { return }
            models.lastInstalled = nil
            models.useModel(name, store: store, freshInstall: true)
        }
        .onAppear { store.settings.appFont.applyToNavigationBars() }
        .task(id: showChats) {
            // Start loading the model as soon as the chats open, so the first reply doesn't wait for it.
            if showChats {
                // Look for the PC first, so the phone's own model isn't loaded for nothing.
                await ComputerFinder.autoConnect(store: store)
                await ComputerControl.syncSettings(store: store)
                ChatController.preload(store: store, models: models)
                await AppUpdater.shared.checkForUpdate()
            }
        }
        .onChange(of: store.settings.unlockCode) { _, _ in
            // The code can only be changed from inside the chats, so stay unlocked while editing it.
            unlocked = true
        }
    }
}
