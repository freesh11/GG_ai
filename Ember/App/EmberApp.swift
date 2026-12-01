import SwiftUI

@main
struct EmberApp: App {
    @StateObject private var store = DataStore()
    @StateObject private var models = ModelManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(models)
                .tint(.orange)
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

    private var showChats: Bool { unlocked || store.settings.unlockCode.isEmpty }

    var body: some View {
        ZStack {
            if showChats {
                TabView(selection: $tab) {
                    CharacterListView(openModels: { tab = 1 }, lock: { unlocked = false })
                        .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right.fill") }
                        .tag(0)
                    ModelsView()
                        .tabItem { Label("Models", systemImage: "cpu") }
                        .tag(1)
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                        .tag(2)
                }
            } else {
                CalculatorView(code: store.settings.unlockCode) { unlocked = true }
            }
            // Covers the chats in the app switcher and when the app isn't in front.
            if showChats && scenePhase != .active && !store.settings.unlockCode.isEmpty {
                CalculatorView(code: "", onUnlock: {}).allowsHitTesting(false)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { unlocked = false }
        }
        .task(id: showChats) {
            // Start loading the model as soon as the chats open, so the first reply doesn't wait for it.
            if showChats { ChatController.preload(store: store, models: models) }
        }
        .onChange(of: store.settings.unlockCode) { _, _ in
            // The code can only be changed from inside the chats, so stay unlocked while editing it.
            unlocked = true
        }
    }
}
