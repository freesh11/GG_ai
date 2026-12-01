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
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            CharacterListView(openModels: { tab = 1 })
                .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right.fill") }
                .tag(0)
            ModelsView()
                .tabItem { Label("Models", systemImage: "cpu") }
                .tag(1)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(2)
        }
    }
}
