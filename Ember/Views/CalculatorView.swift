import SwiftUI
import UIKit

/// A real, working calculator shown when the app opens.
/// Typing the unlock code and pressing "=" opens the chats.
struct CalculatorView: View {
    let code: String
    var onUnlock: () -> Void

    @State private var calc = Calculator()

    private let rows: [[CalcKey]] = [
        [.clear, .sign, .percent, .op(.divide)],
        [.digit("7"), .digit("8"), .digit("9"), .op(.multiply)],
        [.digit("4"), .digit("5"), .digit("6"), .op(.subtract)],
        [.digit("1"), .digit("2"), .digit("3"), .op(.add)],
        [.digit("0"), .dot, .equals],
    ]

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let keyW = (geo.size.width - 20 * 2 - spacing * 3) / 4
            VStack(spacing: spacing) {
                Spacer()
                Text(calc.display)
                    .font(.system(size: 76, weight: .light, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.35)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
                    .contentTransition(.numericText())
                ForEach(rows.indices, id: \.self) { r in
                    HStack(spacing: spacing) {
                        ForEach(rows[r], id: \.self) { key in
                            Button { press(key) } label: {
                                Text(key.label(clearIsAll: calc.clearIsAll))
                                    .font(.system(size: 32, weight: .medium, design: .rounded))
                                    .frame(width: key == .digit("0") ? keyW * 2 + spacing : keyW, height: keyW * 0.82)
                                    .background(key.background(selected: calc.highlighted == key.operation),
                                                in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                                    .foregroundStyle(key.foreground(selected: calc.highlighted == key.operation))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .background(Color(red: 0.16, green: 0.2, blue: 0.27).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func press(_ key: CalcKey) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if key == .equals, !code.isEmpty, calc.typed == code {
            calc = Calculator()
            onUnlock()
            return
        }
        withAnimation(.snappy(duration: 0.15)) { calc.press(key) }
    }
}

extension CalcKey {
    func background(selected: Bool) -> Color {
        switch self {
        case .op, .equals: return selected ? .white : Color(red: 0.91, green: 0.55, blue: 0.24)
        case .clear, .sign, .percent: return Color(red: 0.62, green: 0.67, blue: 0.74)
        default: return Color(red: 0.3, green: 0.36, blue: 0.45)
        }
    }

    func foreground(selected: Bool) -> Color {
        switch self {
        case .op: return selected ? Color(red: 0.91, green: 0.55, blue: 0.24) : .white
        case .clear, .sign, .percent: return Color(red: 0.12, green: 0.15, blue: 0.2)
        default: return .white
        }
    }
}
