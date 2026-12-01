import SwiftUI
import UIKit

/// Night-sky theme: deep space background, scarlet and violet accents, glassy panels.
enum Theme {
    static let scarlet = Color(red: 1.0, green: 0.18, blue: 0.33)
    static let crimson = Color(red: 0.72, green: 0.06, blue: 0.22)
    static let violet = Color(red: 0.55, green: 0.32, blue: 1.0)
    static let spaceTop = Color(red: 0.05, green: 0.02, blue: 0.09)
    static let spaceBottom = Color(red: 0.09, green: 0.02, blue: 0.07)
    static let card = Color.white.opacity(0.07)
    static let cardBorder = Color.white.opacity(0.10)

    static let userBubble = LinearGradient(colors: [scarlet, crimson], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let accentGradient = LinearGradient(colors: [scarlet, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
}

// MARK: - Background

/// The full background: gradient, soft nebula glows and the animated starfield.
struct SpaceBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.spaceTop, Theme.spaceBottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Theme.crimson.opacity(0.35), .clear], center: UnitPoint(x: 0.9, y: 0.05),
                           startRadius: 0, endRadius: 380)
            RadialGradient(colors: [Theme.violet.opacity(0.25), .clear], center: UnitPoint(x: 0.05, y: 0.75),
                           startRadius: 0, endRadius: 420)
            StarfieldView()
            ShootingStarsView()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct Star {
    var x: Double, y: Double, size: Double, speed: Double, phase: Double, tint: Int

    static let all: [Star] = {
        var rng = SeededRandom(seed: 7)
        return (0..<150).map { _ in
            Star(x: rng.next(), y: rng.next(), size: 0.5 + rng.next() * 1.8,
                 speed: 0.3 + rng.next() * 1.0, phase: rng.next() * .pi * 2,
                 tint: Int(rng.next() * 10))
        }
    }()
}

/// Twinkling stars that drift slowly, with an occasional shooting star.
/// Runs at 30 fps to stay light on the battery while the model is working.
struct StarfieldView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                for s in Star.all {
                    let twinkle = 0.45 + 0.55 * (0.5 + 0.5 * sin(t * s.speed * 1.7 + s.phase))
                    let y = (s.y + t * 0.0035 * s.speed).truncatingRemainder(dividingBy: 1.0)
                    let p = CGPoint(x: s.x * size.width, y: y * size.height)
                    let r = s.size * (0.85 + 0.3 * twinkle)
                    let color: Color = s.tint == 0 ? Theme.scarlet : (s.tint == 1 ? Theme.violet : .white)
                    if s.size > 1.7 {
                        ctx.opacity = twinkle * 0.25
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r * 3, y: p.y - r * 3, width: r * 6, height: r * 6)),
                                 with: .color(color))
                    }
                    ctx.opacity = twinkle
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(color))
                }
            }
        }
    }
}

/// Nyxforge's shooting stars: two streaks (accent every 7.3 s, white every 11.9 s), each a 0.85 s ease-in
/// flight across 55% of the width at a 0.7 slope, fading in over the first 15% and out over the last 40%.
/// Drawn at full frame rate on their own so the starfield can stay at 30 fps.
struct ShootingStarsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                for index in 0..<2 {
                    let cycle = index == 0 ? 7.3 : 11.9
                    let k = t.truncatingRemainder(dividingBy: cycle)
                    guard k < 0.85 else { continue }
                    let p = k / 0.85
                    let travel = size.width * 0.55
                    let start = CGPoint(x: size.width * (0.62 + 0.3 * CGFloat(index)), y: size.height * (0.08 + 0.22 * CGFloat(index)))
                    let e = ShootingStarsView.easeIn(p)
                    let pos = CGPoint(x: start.x - travel * e, y: start.y + travel * 0.7 * e)
                    let color = index == 0 ? Theme.scarlet : Color.white
                    var c = ctx
                    c.opacity = ShootingStarsView.opacity(p)
                    c.translateBy(x: pos.x, y: pos.y)
                    c.rotate(by: .radians(-atan2(0.7, 1))) // the head leads along the path
                    // White head on the left, the colour at 70% just behind it, fading to nothing.
                    c.fill(Path(roundedRect: CGRect(x: -75, y: -1.5, width: 150, height: 3), cornerRadius: 1.5),
                           with: .linearGradient(Gradient(stops: [.init(color: .white, location: 0),
                                                                  .init(color: color.opacity(0.7), location: 0.12),
                                                                  .init(color: color.opacity(0), location: 1)]),
                                                 startPoint: CGPoint(x: -75, y: 0), endPoint: CGPoint(x: 75, y: 0)))
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Opacity keyframes 0 → 1 → 1 → 0 at 0, 0.15, 0.6, 1 (linear between them).
    static func opacity(_ p: Double) -> Double {
        if p < 0.15 { return p / 0.15 }
        if p < 0.6 { return 1 }
        return max(0, (1 - p) / 0.4)
    }

    /// Core Animation's ease-in curve, cubic-bezier(0.42, 0, 1, 1).
    static func easeIn(_ x: Double) -> Double {
        // Solve bezierX(t) = x for t, then return bezierY(t).
        func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * 0.42 + 3 * (1 - t) * t * t + t * t * t }
        func by(_ t: Double) -> Double { 3 * (1 - t) * t * t + t * t * t }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<30 {
            t = (lo + hi) / 2
            if bx(t) < x { lo = t } else { hi = t }
        }
        return by(t)
    }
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

/// Small deterministic random generator so the sky looks the same every launch.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    /// A number in 0..<1.
    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }
}

// MARK: - Modifiers

extension View {
    /// Starry background behind a List, Form or ScrollView.
    func spaceBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background { SpaceBackground() }
    }

    /// Glassy card used for list rows.
    func glassRow() -> some View {
        listRowBackground(Theme.card)
    }

    func glassTabBar() -> some View {
        self
            .toolbarBackground(.ultraThinMaterial, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
    }

    /// Frosted glass chat bubble.
    func glassBubble() -> some View {
        self
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.cardBorder))
    }

    /// Glass navigation bar so the stars show through.
    func glassNavBar() -> some View {
        self
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}
