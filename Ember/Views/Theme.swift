import SwiftUI
import UIKit

/// Clean athletic look: deep charcoal, space and thin lines instead of boxes, bold numbers, and one accent.
enum Theme {
    static let scarlet = Color(red: 1.0, green: 0.231, blue: 0.361) // #FF3B5C, only for main actions and what's active
    static let ground = Color(red: 0.067, green: 0.071, blue: 0.078) // #111214, also text on scarlet (white is too faint on it)
    static let surface = Color(red: 0.106, green: 0.114, blue: 0.125) // #1B1D20
    static let raised = Color(red: 0.149, green: 0.161, blue: 0.176) // #26292D
    static let line = Color.white.opacity(0.08)
    static let good = Color(red: 0.29, green: 0.87, blue: 0.5)
    /// *Actions* in chats: softer than what's said out loud.
    static let action = Color(red: 0.706, green: 0.725, blue: 0.757)
    /// Chat bubbles stay squarer than the rest of the (round) UI; the corner by the speaker is tighter.
    static let bubbleRadius: CGFloat = 14
}

/// Blur + fade used when switching between the calculator and the chats.
struct BlurFade: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 22 : 0)
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 1.03 : 1)
    }
}

extension AnyTransition {
    static var blurFade: AnyTransition {
        .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
    }
}

/// Fades a tab's page in when you switch to it.
struct PageFade: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.985)
            .onAppear { withAnimation(.easeOut(duration: 0.2)) { shown = true } }
            .onDisappear { shown = false }
    }
}

/// Keeps the display at 120 Hz for a moment (typing, keyboard, page changes), so iOS doesn't start slow and ramp up.
/// It stops by itself, so it costs no battery the rest of the time. Low Power Mode still caps the display at 60.
@MainActor
enum HighRefresh {
    private final class Ticker: NSObject {
        @MainActor @objc func tick(_ link: CADisplayLink) {
            if CACurrentMediaTime() > HighRefresh.until { link.isPaused = true }
        }
    }

    private static var until: CFTimeInterval = 0
    private static let link: CADisplayLink = {
        let l = CADisplayLink(target: Ticker(), selector: #selector(Ticker.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        return l
    }()

    static func hold(for seconds: CFTimeInterval = 0.8) {
        until = CACurrentMediaTime() + seconds
        link.isPaused = false
    }

    /// Every text box and the keyboard, app-wide.
    static func watchTyping() {
        for name in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification,
                     UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillHideNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { hold() }
            }
        }
    }
}

// MARK: - Modifiers

extension View {
    /// Charcoal page behind a List or ScrollView, and in the bar above it.
    func pageBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.ground.ignoresSafeArea())
            .toolbarBackground(Theme.ground, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }

    /// Tab pages have no navigation bar, so this keeps scrolled text from showing behind the clock.
    func statusBarCover() -> some View {
        overlay(alignment: .top) {
            Color.clear.frame(height: 0).background(Theme.ground, ignoresSafeAreaEdges: .top)
        }
    }
}

extension ToolbarContent {
    /// No glass capsule behind plain text in the bar (iOS 26 puts one behind everything).
    @ToolbarContentBuilder func plainInBar() -> some ToolbarContent {
        if #available(iOS 26.0, *) { sharedBackgroundVisibility(.hidden) } else { self }
    }
}
