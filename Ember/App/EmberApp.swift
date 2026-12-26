import SwiftUI
import UIKit

/// Lets iOS wake the app to finish model downloads that kept going after it was closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        HighRefresh.watchTyping()
        Probe.shared.start()
        return true
    }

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
    @State private var store = DataStore()
    private let models = ModelManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(models)
                .tint(Theme.scarlet)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { store.flush(wait: true) }
                    if phase == .active { models.refresh() }
                }
        }
    }
}

struct RootView: View {
    @Environment(DataStore.self) private var store
    @Environment(ModelManager.self) private var models
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlocked = false
    @State private var tab = 0
    @State private var chatPath: [UUID] = []
    private let updater = AppUpdater.shared

    private var showChats: Bool { unlocked || store.settings.unlockCode.isEmpty }

    var body: some View {
        let _ = Probe.hit("Root")
        ZStack {
            if showChats {
                // The system tab bar is hidden; PillTabBar floats at the bottom instead.
                TabView(selection: $tab) {
                    CharacterListView(path: $chatPath, openModels: { tab = 1 }, openSettings: { tab = 2 }, lock: {
                        withAnimation(.easeInOut(duration: 0.45)) { unlocked = false }
                    })
                        .modifier(PageFade())
                        .toolbar(.hidden, for: .tabBar)
                        .tag(0)
                    CharacterBrowserView(onOpenChat: { id in tab = 0; chatPath = [id] }, showDone: false)
                        .modifier(PageFade())
                        .toolbar(.hidden, for: .tabBar)
                        .tag(3)
                    NavigationStack { ComputerView().toolbar(.hidden, for: .navigationBar) }
                        .modifier(PageFade())
                        .toolbar(.hidden, for: .tabBar)
                        .tag(4)
                    ModelsView()
                        .modifier(PageFade())
                        .toolbar(.hidden, for: .tabBar)
                        .tag(1)
                    SettingsView()
                        .modifier(PageFade())
                        .toolbar(.hidden, for: .tabBar)
                        .tag(2)
                }
                .background(Theme.ground.ignoresSafeArea()) // what shows while a page fades in
                .onChange(of: tab) { _, _ in HighRefresh.hold() }
                .onChange(of: chatPath) { _, _ in HighRefresh.hold() }
                // An inset on the TabView doesn't reach the pages inside it, so the bar floats on top
                // and each page makes its own room with `.tabBarRoom()`.
                .overlay {
                    // Hidden inside a chat. While typing it stays put behind the keyboard instead of riding up on it;
                    // no keyboard flag, because a flag missed its "hide" when the app locked and kept the bar gone.
                    if !(tab == 0 && !chatPath.isEmpty) {
                        // Full height, or the keyboard still pushes the bar halfway up.
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            PillTabBar(tab: $tab, dot: updater.updateAvailable ? 2 : nil)
                                .offset(y: PillTabBar.homeIndicatorGap) // sink into the home-indicator strip
                        }
                        .ignoresSafeArea(.keyboard)
                    }
                }
                .preferredColorScheme(.dark)
                .font(store.settings.appFont.font(.body))
                .environment(\.appFont, store.settings.appFont)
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
        .onChange(of: models.lastInstalled, initial: true) { _, name in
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

/// Floating, fully round tab bar. Tags match the TabView's.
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
        (0, "Chats", "bubble.left"), (3, "Discover", "safari"),
        (4, "Computer", "desktopcomputer"), (1, "Models", "cpu"), (2, "Settings", "slider.horizontal.3"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.items, id: \.tag) { item in
                let on = tab == item.tag
                Button { tab = item.tag } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon).font(.system(size: 19, weight: on ? .bold : .medium)).frame(height: 24)
                            .overlay(alignment: .topTrailing) {
                                if dot == item.tag { Circle().fill(Theme.scarlet).frame(width: 8, height: 8).offset(x: 6, y: -1) }
                            }
                        Text(item.title).font(.system(size: 11, weight: on ? .bold : .semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(on ? Theme.scarlet : Color(red: 0.627, green: 0.647, blue: 0.678))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityValue(dot == item.tag ? "Update available" : "")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(.easeOut(duration: 0.15), value: tab)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        // The shadow is on the plain capsule, not the icons, which is far cheaper to draw every frame.
        .background { Capsule().fill(Theme.raised).shadow(color: .black.opacity(0.5), radius: 16, y: 10) }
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
