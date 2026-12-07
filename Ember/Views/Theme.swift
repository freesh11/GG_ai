import SwiftUI
import UIKit

/// Night-sky theme: deep space background, scarlet and violet accents, glassy panels.
enum Theme {
    static let scarlet = Color(red: 1.0, green: 0.231, blue: 0.361) // #FF3B5C
    static let crimson = Color(red: 0.72, green: 0.06, blue: 0.22)
    static let violet = Color(red: 0.55, green: 0.32, blue: 1.0)
    static let card = Color.white.opacity(0.08)
    static let cardBorder = Color.white.opacity(0.09)
    /// Chat bubbles stay squarer than the rest of the (round) UI; the corner by the speaker is tighter.
    static let bubbleRadius: CGFloat = 14
    static let accentGradient = LinearGradient(colors: [scarlet, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
}

// MARK: - Background

/// The full background: gradient, soft nebula glows and the animated starfield.
/// AMOLED background: pure black with Nyxforge's starfield, its breathing accent glows and shooting stars.
struct SpaceBackground: View {
    var body: some View {
        ZStack {
            Color.black
            StarfieldView()
            ShootingStarsView()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// One of Nyxforge's random particles (all values 0...1), made once so every screen shows the same sky.
struct Star {
    var x: Double, y: Double, size: Double, sway: Double, speed: Double

    static let count = 36 // Nyxforge: stars = amount × 1.5 (default amount 24), capped at 44
    static let all: [Star] = {
        var rng = SeededRandom(seed: 7)
        return (0..<count).map { _ in
            Star(x: rng.next(), y: rng.next(), size: rng.next(), sway: rng.next(), speed: rng.next())
        }
    }()

    // Every third star is far, the next middle, the next close: far ones small and dim, close ones big and bright.
    static let tierScale: [Double] = [0.55, 1, 1.6]
    static let tierAlpha: [Double] = [0.45, 0.75, 1]
}

/// Nyxforge's star background, drawn the same way:
/// far stars are soft dots that only pulse; nearer ones are four-pointed stars with a halo that pulse, breathe in size,
/// sway sideways and turn slightly. One in four near stars is the accent colour. Glows of the accent breathe at the top
/// and (hue-shifted) at the bottom. 30 fps to stay light while the model runs.
struct StarfieldView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            Canvas(rendersAsynchronously: true) { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                drawGlows(&ctx, size: size, t: t)
                for (index, star) in Star.all.enumerated() {
                    drawStar(&ctx, star: star, index: index, size: size, t: t)
                }
            }
        }
    }

    /// Core Animation's ease-in-out, autoreversing between `from` and `to` every `duration` seconds.
    static func breathe(_ t: Double, from: Double, to: Double, duration: Double) -> Double {
        var u = t.truncatingRemainder(dividingBy: duration * 2) / duration
        if u > 1 { u = 2 - u }
        return from + (to - from) * easeInOut(u)
    }

    /// cubic-bezier(0.42, 0, 0.58, 1).
    static func easeInOut(_ x: Double) -> Double {
        func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * 0.42 + 3 * (1 - t) * t * t * 0.58 + t * t * t }
        func by(_ t: Double) -> Double { 3 * (1 - t) * t * t + t * t * t }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<24 {
            t = (lo + hi) / 2
            if bx(t) < x { lo = t } else { hi = t }
        }
        return by(t)
    }

    private func drawGlows(_ ctx: inout GraphicsContext, size: CGSize, t: Double) {
        let w = size.width, h = size.height
        // Top: accent at 20% fading to 6% halfway out, then nothing; an ellipse centred at the top middle.
        var top = ctx
        top.opacity = StarfieldView.breathe(t, from: 0.65, to: 1, duration: 8)
        top.translateBy(x: w * 0.5, y: 0)
        top.scaleBy(x: w * 0.8, y: h * 0.62)
        top.fill(Path(CGRect(x: -0.5 / 0.8, y: 0, width: 1 / 0.8, height: 1 / 0.62)),
                 with: .radialGradient(Gradient(stops: [.init(color: Theme.scarlet.opacity(0.2), location: 0),
                                                        .init(color: Theme.scarlet.opacity(0.06), location: 0.5),
                                                        .init(color: .clear, location: 1)]),
                                       center: .zero, startRadius: 0, endRadius: 1))
        // Bottom-left: the accent with its hue turned by -0.12 (Nyxforge's NXIShiftedHue), at 10%, fading out.
        var under = ctx
        under.translateBy(x: w * 0.1, y: h)
        under.scaleBy(x: w * 0.85, y: h * 0.45)
        under.fill(Path(CGRect(x: -0.1 / 0.85, y: -1 / 0.45, width: 1 / 0.85, height: 1 / 0.45)),
                   with: .radialGradient(Gradient(colors: [Color(hue: 0.852, saturation: 0.82, brightness: 1).opacity(0.1), .clear]),
                                         center: .zero, startRadius: 0, endRadius: 1))
    }

    private func drawStar(_ ctx: inout GraphicsContext, star: Star, index: Int, size: CGSize, t: Double) {
        let tier = index % 3
        let peak = Star.tierAlpha[tier] * 0.8
        let beat = 2.2 + star.speed * 3.2
        let spot = CGPoint(x: star.x * size.width, y: star.y * size.height)
        var c = ctx

        if tier == 0 {
            // Far: a small soft dot that only pulses.
            let side = 2 + star.size * 2
            c.opacity = StarfieldView.breathe(t, from: peak * 0.15, to: peak, duration: beat * 0.7)
            c.translateBy(x: spot.x, y: spot.y)
            c.scaleBy(x: side / 16, y: side / 16)
            c.fill(Path(ellipseIn: CGRect(x: -8, y: -8, width: 16, height: 16)),
                   with: .radialGradient(Gradient(stops: [.init(color: .white, location: 0),
                                                          .init(color: .white.opacity(0.35), location: 0.45),
                                                          .init(color: .clear, location: 1)]),
                                         center: .zero, startRadius: 0, endRadius: 8))
            return
        }

        let depth = Star.tierScale[tier]
        let side = (9 + star.size * 8) * depth
        let sway = (2 + star.sway * 4) * depth
        let color: Color = index % 4 == 1 ? Theme.scarlet : .white
        c.opacity = StarfieldView.breathe(t, from: peak * 0.2, to: peak, duration: beat)
        c.translateBy(x: spot.x + StarfieldView.breathe(t, from: -sway, to: sway, duration: beat * 1.9), y: spot.y)
        c.rotate(by: .radians(StarfieldView.breathe(t, from: -0.25, to: 0.25, duration: beat * 2.3)))
        let scale = side / 32 * StarfieldView.breathe(t, from: 0.75, to: 1.1, duration: beat)
        c.scaleBy(x: scale, y: scale)
        // A soft halo behind a sharp four-pointed star (32-unit sprite: points 11 long, 2.2 between).
        c.fill(Path(ellipseIn: CGRect(x: -16, y: -16, width: 32, height: 32)),
               with: .radialGradient(Gradient(stops: [.init(color: color.opacity(0.45), location: 0),
                                                      .init(color: color.opacity(0.15), location: 0.25),
                                                      .init(color: color.opacity(0), location: 1)]),
                                     center: .zero, startRadius: 0, endRadius: 16))
        c.fill(StarfieldView.starPath, with: .color(color))
    }

    static let starPath: Path = {
        var p = Path()
        for point in 0..<8 {
            let length = point % 2 == 0 ? 11.0 : 2.2
            let angle = Double(point) * .pi / 4 - .pi / 2
            let corner = CGPoint(x: length * cos(angle), y: length * sin(angle))
            if point == 0 { p.move(to: corner) } else { p.addLine(to: corner) }
        }
        p.closeSubpath()
        return p
    }()
}

struct ShootingStarsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            Canvas(rendersAsynchronously: true) { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                for index in 0..<2 {
                    let cycle = index == 0 ? 7.3 : 11.9
                    let k = t.truncatingRemainder(dividingBy: cycle)
                    guard k < 1.5 else { continue }
                    let p = k / 1.5
                    let travel = size.width * 0.55
                    let start = CGPoint(x: size.width * (0.62 + 0.3 * CGFloat(index)), y: size.height * (0.08 + 0.22 * CGFloat(index)))
                    let e = ShootingStarsView.easeIn(p)
                    let pos = CGPoint(x: start.x - travel * e, y: start.y + travel * 0.7 * e)
                    let color = index == 0 ? Theme.scarlet : Color.white
                    var c = ctx
                    c.opacity = ShootingStarsView.opacity(p) * 0.7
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

    /// Round card behind a list row that stands on its own (Chats list).
    func cardRow() -> some View {
        listRowBackground(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Theme.card)
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.5)))
    }

    /// The character's chat bubble: flat card, squarer corners, tight top-left corner.
    func glassBubble() -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: Theme.bubbleRadius,
                                           bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: Theme.bubbleRadius,
                                           style: .continuous)
        return self
            .background(Theme.card, in: shape)
            .overlay(shape.stroke(Theme.cardBorder, lineWidth: 0.5))
    }

    /// Glass navigation bar so the stars show through.
    func glassNavBar() -> some View {
        self
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}
