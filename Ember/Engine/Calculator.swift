import Foundation

// MARK: - Keys

enum CalcOp: Hashable { case add, subtract, multiply, divide }

enum CalcKey: Hashable {
    case digit(String), dot, clear, sign, percent, op(CalcOp), equals

    var operation: CalcOp? { if case .op(let o) = self { return o } else { return nil } }

    func label(clearIsAll: Bool) -> String {
        switch self {
        case .digit(let d): return d
        case .dot: return "."
        case .clear: return clearIsAll ? "AC" : "C"
        case .sign: return "±"
        case .percent: return "%"
        case .equals: return "="
        case .op(let o):
            switch o { case .add: return "+"; case .subtract: return "−"; case .multiply: return "×"; case .divide: return "÷" }
        }
    }
}

// MARK: - Calculator logic

struct Calculator {
    /// Text on screen.
    private(set) var display = "0"
    /// Exactly what was typed for the current number (used for the unlock code).
    private(set) var typed = ""
    private var accumulator: Double? = nil
    private var pending: CalcOp? = nil
    private var startNewNumber = true
    /// Operator shown as selected while waiting for the next number.
    private(set) var highlighted: CalcOp? = nil

    var clearIsAll: Bool { typed.isEmpty }

    mutating func press(_ key: CalcKey) {
        switch key {
        case .digit(let d):
            if startNewNumber { display = "0"; typed = ""; startNewNumber = false }
            guard typed.filter(\.isNumber).count < 9 else { return }
            typed += d
            display = display == "0" ? d : display + d
            highlighted = nil
        case .dot:
            if startNewNumber { display = "0"; typed = ""; startNewNumber = false }
            if !display.contains(".") { display += "."; typed += "." }
            highlighted = nil
        case .clear:
            if typed.isEmpty {
                self = Calculator()
            } else {
                display = "0"; typed = ""; startNewNumber = true
            }
        case .sign:
            let v = -value
            display = Calculator.format(v)
            typed = ""
        case .percent:
            display = Calculator.format(value / 100)
            typed = ""
        case .op(let o):
            if pending != nil && !startNewNumber { evaluate() } else if accumulator == nil || !startNewNumber { accumulator = value }
            pending = o
            highlighted = o
            startNewNumber = true
            typed = ""
        case .equals:
            evaluate()
            pending = nil
            highlighted = nil
            typed = ""
        }
    }

    private var value: Double { Double(display.replacingOccurrences(of: ",", with: "")) ?? 0 }

    private mutating func evaluate() {
        guard let op = pending, let a = accumulator else { accumulator = value; startNewNumber = true; return }
        let b = value
        let result: Double
        switch op {
        case .add: result = a + b
        case .subtract: result = a - b
        case .multiply: result = a * b
        case .divide:
            guard b != 0 else { self = Calculator(); display = "Error"; return }
            result = a / b
        }
        display = Calculator.format(result)
        accumulator = result
        startNewNumber = true
    }

    static func format(_ v: Double) -> String {
        if !v.isFinite { return "Error" }
        if abs(v) >= 1e9 || (abs(v) < 1e-6 && v != 0) {
            return String(format: "%.4g", v)
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.maximumFractionDigits = 8
        f.minimumFractionDigits = 0
        f.decimalSeparator = "."
        return f.string(from: NSNumber(value: v)) ?? "0"
    }
}
