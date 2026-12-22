import SwiftUI
import UIKit

/// A full, working calculator shown when the app opens (basic and scientific, with history and memory).
/// Typing exactly the unlock code and pressing "=" opens the chats.
struct CalculatorView: View {
    let code: String
    var onUnlock: () -> Void

    @State private var calc = Calculator()
    /// Keys as pressed: the calculator drops leading zeros, which made codes like 0123 impossible to enter.
    @State private var typed = ""
    @State private var showHistory = false
    @AppStorage("calcScientific") private var scientific = false

    private let basicRows: [[CalcKey]] = [
        [.clear, .sign, .post(.percent), .op(.divide)],
        [.digit("7"), .digit("8"), .digit("9"), .op(.multiply)],
        [.digit("4"), .digit("5"), .digit("6"), .op(.subtract)],
        [.digit("1"), .digit("2"), .digit("3"), .op(.add)],
    ]

    // The iPhone's scientific keys.
    private let sciRows: [[CalcKey]] = [
        [.second, .open, .close, .memory(.clear), .memory(.add), .memory(.subtract)],
        [.memory(.recall), .post(.square), .post(.cube), .op(.power), .fn(.exp), .fn(.pow10)],
        [.post(.inverse), .fn(.sqrt), .fn(.cbrt), .op(.root), .fn(.ln), .fn(.log10)],
        [.post(.factorial), .fn(.sin), .fn(.cos), .fn(.tan), .const(.e), .op(.ee)],
        [.angle, .fn(.sinh), .fn(.cosh), .fn(.tanh), .const(.pi), .rand],
    ]

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = scientific ? 9 : 12
            let width = geo.size.width - 40
            let keyW = (width - spacing * 3) / 4
            let keyH = keyW * (scientific ? 0.62 : 0.82)
            let sciW = (width - 6 * 5) / 6
            VStack(spacing: spacing) {
                topBar
                Spacer(minLength: 0)
                display
                if scientific {
                    VStack(spacing: 6) {
                        ForEach(sciRows.indices, id: \.self) { r in
                            HStack(spacing: 6) {
                                ForEach(sciRows[r], id: \.self) { base in
                                    keyButton(base.shifted(calc.second), width: sciW, height: sciW * 0.68, size: 17)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                ForEach(basicRows.indices, id: \.self) { r in
                    HStack(spacing: spacing) {
                        ForEach(basicRows[r], id: \.self) { key in
                            keyButton(key, width: keyW, height: keyH, size: scientific ? 27 : 32)
                        }
                    }
                }
                HStack(spacing: spacing) {
                    modeMenu(width: keyW, height: keyH)
                    ForEach([CalcKey.digit("0"), .dot, .equals], id: \.self) { key in
                        keyButton(key, width: keyW, height: keyH, size: scientific ? 27 : 32)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .animation(.snappy(duration: 0.3), value: scientific)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showHistory) { history }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { showHistory = true } label: {
                Image(systemName: "list.bullet").font(.system(size: 20, weight: .medium))
                    .foregroundStyle(CalcKey.orange)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("History")
            Spacer()
            if calc.memory != 0 { Text("M") }
            if calc.radians { Text("Rad") }
        }
        .font(.system(size: 15, weight: .medium, design: .rounded))
        .foregroundStyle(.gray)
    }

    private var display: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(calc.secondary.isEmpty ? " " : calc.secondary)
                .font(.system(size: scientific ? 22 : 28, weight: .light, design: .rounded))
                .foregroundStyle(.gray)
            Text(calc.display)
                .font(.system(size: scientific ? 58 : 76, weight: .light, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.35)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        // Swipe across the number to delete the last digit, like the iPhone.
        .gesture(DragGesture(minimumDistance: 20).onEnded { g in
            if abs(g.translation.width) > 40, !calc.clearIsAll { press(.clear) }
        })
        .contextMenu {
            Button { UIPasteboard.general.string = calc.display } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
    }

    private func modeMenu(width: CGFloat, height: CGFloat) -> some View {
        Menu {
            Picker("Mode", selection: $scientific) {
                Label("Basic", systemImage: "plus.forwardslash.minus").tag(false)
                Label("Scientific", systemImage: "function").tag(true)
            }
            Button { showHistory = true } label: { Label("History", systemImage: "list.bullet") }
        } label: {
            Image(systemName: "plus.forwardslash.minus")
                .font(.system(size: scientific ? 22 : 26, weight: .medium))
                .frame(width: width, height: height)
                .background(CalcKey.slate, in: RoundedRectangle(cornerRadius: min(22, height / 2), style: .continuous))
                .foregroundStyle(.white)
        }
        .accessibilityLabel("Calculator mode")
    }

    private func keyButton(_ key: CalcKey, width: CGFloat, height: CGFloat, size: CGFloat) -> some View {
        let active = key == .second && calc.second
        return Button { press(key) } label: {
            Text(key.label(clearIsAll: calc.clearIsAll, radians: calc.radians))
                .font(.system(size: size, weight: .medium, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: width, height: height)
                .background(key.background(active: active), in: RoundedRectangle(cornerRadius: min(22, height / 2), style: .continuous))
                .foregroundStyle(key.foreground(active: active))
        }
        .buttonStyle(.plain)
    }

    private var history: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Clear") { calc.clearHistory() }.disabled(calc.history.isEmpty)
                Spacer()
                Text("History").font(.headline)
                Spacer()
                Button("Done") { showHistory = false }.bold()
            }
            .tint(CalcKey.orange)
            .padding()
            if calc.history.isEmpty {
                Spacer()
                Text("No calculations yet").foregroundStyle(.gray)
                Spacer()
            } else {
                List(calc.history) { item in
                    Button {
                        calc.insert(item.value)
                        showHistory = false
                    } label: {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(item.expression).font(.system(size: 17, design: .rounded)).foregroundStyle(.gray)
                            Text(item.result).font(.system(size: 28, weight: .light, design: .rounded)).foregroundStyle(.white)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func press(_ key: CalcKey) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if key == .equals, !code.isEmpty, calc.entry == code || typed == code {
            calc = Calculator()
            typed = ""
            onUnlock()
            return
        }
        switch key {
        case .digit(let d): typed += d
        case .clear: typed = calc.clearIsAll ? "" : String(typed.dropLast())
        case .equals: typed = ""
        default: typed += "x"
        }
        withAnimation(.snappy(duration: 0.15)) { calc.press(key) }
    }
}

extension CalcKey {
    static let orange = Color(red: 0.91, green: 0.55, blue: 0.24)
    static let slate = Color(red: 0.3, green: 0.36, blue: 0.45)
    static let lightGray = Color(red: 0.62, green: 0.67, blue: 0.74)
    static let darkSlate = Color(red: 0.17, green: 0.2, blue: 0.25)

    private var isTopRow: Bool { self == .clear || self == .sign || self == .post(.percent) }

    func background(active: Bool) -> Color {
        if active { return CalcKey.lightGray }
        switch self {
        case .op(.add), .op(.subtract), .op(.multiply), .op(.divide), .equals: return CalcKey.orange
        case .digit, .dot: return CalcKey.slate
        default: return isTopRow ? CalcKey.lightGray : CalcKey.darkSlate
        }
    }

    func foreground(active: Bool) -> Color {
        active || isTopRow ? Color(red: 0.12, green: 0.15, blue: 0.2) : .white
    }
}
