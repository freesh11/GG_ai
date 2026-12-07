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
    @State private var chatPath: [UUID] = []
    @State private var keyboardUp = false
    @ObservedObject private var updater = AppUpdater.shared

    private var showChats: Bool { unlocked || store.settings.unlockCode.isEmpty }

    var body: some View {
        ZStack {
            if showChats {
                // The system tab bar is hidden; PillTabBar floats at the bottom instead.
                TabView(selection: $tab) {
                    CharacterListView(path: $chatPath, openModels: { tab = 1 }, openSettings: { tab = 2 }, lock: {
                        withAnimation(.easeInOut(duration: 0.45)) { unlocked = false }
                    })
                        .toolbar(.hidden, for: .tabBar)
                        .tag(0)
                    CharacterBrowserView(onOpenChat: { id in tab = 0; chatPath = [id] }, showDone: false)
                        .toolbar(.hidden, for: .tabBar)
                        .tag(3)
                    NavigationStack { ComputerView() }
                        .toolbar(.hidden, for: .tabBar)
                        .tag(4)
                    ModelsView()
                        .toolbar(.hidden, for: .tabBar)
                        .tag(1)
                    SettingsView()
                        .toolbar(.hidden, for: .tabBar)
                        .tag(2)
                }
                // An inset on the TabView doesn't reach the pages inside it, so the bar floats on top
                // and each page makes its own room with `.tabBarRoom()`.
                .overlay(alignment: .bottom) {
                    // Out of the way inside a chat and while typing.
                    if !(tab == 0 && !chatPath.isEmpty) && !keyboardUp {
                        PillTabBar(tab: $tab, dot: updater.updateAvailable ? 2 : nil)
                            .offset(y: PillTabBar.homeIndicatorGap) // sink into the home-indicator strip
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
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

/// Floating, fully round tab bar (design A). Tags match the TabView's.
struct PillTabBar: View {
    @Binding var tab: Int
    /// Tab that gets a small dot (an update is waiting in Settings).
    var dot: Int? = nil

    /// How far the bar can drop into the bottom safe area and still clear the home indicator (0 on Home-button phones).
    static var homeIndicatorGap: CGFloat {
        let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow
        return max(0, (window?.safeAreaInsets.bottom ?? 0) - 20)
    }

    /// Space a page leaves at its bottom so its last item ends above the bar: bar height (62) less the sink, plus a gap.
    static var room: CGFloat { 62 - homeIndicatorGap + 20 }

    private static let items: [(tag: Int, title: String, icon: String)] = [
        (0, "Chats", "bubble.left.and.bubble.right.fill"), (3, "Discover", "safari"),
        (4, "Computer", "desktopcomputer"), (1, "Models", "cpu"), (2, "Settings", "slider.horizontal.3"),
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.items, id: \.tag) { item in
                let on = tab == item.tag
                Button { tab = item.tag } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.icon).font(.system(size: 17, weight: .semibold))
                        Text(item.title).font(.system(size: 10, weight: on ? .bold : .semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(on ? Color.white : Color.white.opacity(0.55))
                    .background(on ? Theme.scarlet : Color.clear, in: Capsule())
                    .overlay(alignment: .topTrailing) {
                        if dot == item.tag { Circle().fill(on ? Color.white : Theme.scarlet).frame(width: 8, height: 8).padding(8) }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(6)
        .background(Color(red: 0.11, green: 0.11, blue: 0.14).opacity(0.94), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        .padding(.horizontal, 16)
    }
}

extension View {
    /// Lets a page scroll its last item clear of the floating tab bar.
    func tabBarRoom() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: PillTabBar.room).allowsHitTesting(false)
        }
    }
}
