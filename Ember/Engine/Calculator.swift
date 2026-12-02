import Foundation

// MARK: - Keys

enum CalcOp: Hashable { case add, subtract, multiply, divide, power, root, ee }
/// Functions written before their argument, like sin( or √(.
enum CalcFn: Hashable { case sin, cos, tan, asin, acos, atan, sinh, cosh, tanh, asinh, acosh, atanh,
                        ln, log10, log2, sqrt, cbrt, exp, pow10, pow2 }
/// Functions written after their argument, like ² or !.
enum CalcPost: Hashable { case square, cube, inverse, factorial, percent }
enum CalcConst: Hashable {
    case pi, e, value(Double)
    var value: Double {
        switch self { case .pi: return .pi; case .e: return M_E; case .value(let v): return v }
    }
}
enum CalcMem: Hashable { case clear, add, subtract, recall }

enum CalcKey: Hashable {
    case digit(String), dot, clear, sign, op(CalcOp), equals
    case open, close, fn(CalcFn), post(CalcPost), const(CalcConst), rand, memory(CalcMem), second, angle

    /// The 2nd key swaps some functions for their inverses, like the iPhone calculator.
    func shifted(_ on: Bool) -> CalcKey {
        guard on, case .fn(let f) = self else { return self }
        let swap: [CalcFn: CalcFn] = [.sin: .asin, .cos: .acos, .tan: .atan, .sinh: .asinh, .cosh: .acosh,
                                      .tanh: .atanh, .pow10: .pow2, .log10: .log2]
        return .fn(swap[f] ?? f)
    }

    func label(clearIsAll: Bool, radians: Bool) -> String {
        switch self {
        case .digit(let d): return d
        case .dot: return "."
        case .clear: return clearIsAll ? "AC" : "⌫"
        case .sign: return "±"
        case .equals: return "="
        case .open: return "("
        case .close: return ")"
        case .rand: return "Rand"
        case .second: return "2nd"
        case .angle: return radians ? "Deg" : "Rad"
        case .op(let o):
            switch o {
            case .add: return "+"; case .subtract: return "−"; case .multiply: return "×"; case .divide: return "÷"
            case .power: return "xʸ"; case .root: return "ʸ√x"; case .ee: return "EE"
            }
        case .fn(let f):
            switch f {
            case .sin: return "sin"; case .cos: return "cos"; case .tan: return "tan"
            case .asin: return "sin⁻¹"; case .acos: return "cos⁻¹"; case .atan: return "tan⁻¹"
            case .sinh: return "sinh"; case .cosh: return "cosh"; case .tanh: return "tanh"
            case .asinh: return "sinh⁻¹"; case .acosh: return "cosh⁻¹"; case .atanh: return "tanh⁻¹"
            case .ln: return "ln"; case .log10: return "log₁₀"; case .log2: return "log₂"
            case .sqrt: return "√x"; case .cbrt: return "∛x"
            case .exp: return "eˣ"; case .pow10: return "10ˣ"; case .pow2: return "2ˣ"
            }
        case .post(let p):
            switch p {
            case .square: return "x²"; case .cube: return "x³"; case .inverse: return "1/x"
            case .factorial: return "x!"; case .percent: return "%"
            }
        case .const(let c):
            switch c { case .pi: return "π"; case .e: return "e"; case .value(let v): return Calculator.format(v) }
        case .memory(let m):
            switch m { case .clear: return "mc"; case .add: return "m+"; case .subtract: return "m−"; case .recall: return "mr" }
        }
    }
}

// MARK: - Calculator

/// An expression calculator like the iPhone's: you build the whole sum on screen ("12×(3+4)²"),
/// it follows the order of operations, and "=" shows the answer with the sum above it.
struct Calculator {
    enum Tok: Hashable { case num(String), op(CalcOp), open, close, fn(CalcFn), post(CalcPost), const(CalcConst) }

    struct HistoryItem: Identifiable, Hashable {
        let id = UUID()
        let expression: String
        let value: Double
        var result: String { Calculator.format(value) }
    }

    private(set) var tokens: [Tok] = []
    /// The answer after "=", shown until you start something new.
    private(set) var result: Double? = nil
    private(set) var lastExpression = ""
    private(set) var error = false
    private(set) var memory: Double = 0
    private(set) var history: [HistoryItem] = []
    private(set) var radians = false
    private(set) var second = false

    // MARK: What's on screen

    var expression: String { tokens.map(Calculator.text).joined() }

    var display: String {
        if error { return "Error" }
        if let result { return Calculator.format(result) }
        return tokens.isEmpty ? "0" : expression
    }

    /// Small line above: the sum after "=", or a live preview of the answer while typing.
    var secondary: String {
        if result != nil { return lastExpression }
        guard tokens.count > 1, let v = try? Calculator.evaluate(tokens, radians: radians), v.isFinite else { return "" }
        return Calculator.format(v)
    }

    var clearIsAll: Bool { tokens.isEmpty || result != nil || error }

    /// Exactly what has been typed (for the unlock code).
    var entry: String { result == nil && !error ? expression : "" }

    // MARK: Keys

    mutating func press(_ key: CalcKey) {
        if error && key != .second && key != .angle { reset() }
        switch key {
        case .digit(let d):
            startFresh()
            if case .num(let s)? = tokens.last {
                guard s.filter(\.isNumber).count < 15 else { return }
                tokens[tokens.count - 1] = .num(s == "0" ? d : s == "-0" ? "-" + d : s + d)
            } else {
                tokens.append(.num(d))
            }
        case .dot:
            startFresh()
            if case .num(let s)? = tokens.last {
                if !s.contains(".") { tokens[tokens.count - 1] = .num(s == "-" ? "-0." : s + ".") }
            } else {
                tokens.append(.num("0."))
            }
        case .op(let o):
            startFromResult()
            if case .op(let prev)? = tokens.last, o == .subtract, prev != .add, prev != .subtract {
                tokens.append(.op(o)) // minus sign, like 5×−3
                return
            }
            while case .op? = tokens.last { tokens.removeLast() }
            if endsWithValue || o == .subtract { tokens.append(.op(o)) }
            else if tokens.isEmpty { tokens = [.num("0"), .op(o)] }
        case .open:
            startFresh()
            tokens.append(.open)
        case .close:
            if openCount > 0 && endsWithValue { tokens.append(.close) }
        case .fn(let f):
            if let r = result {
                // Applies to the answer: √ after "= 9" gives √(9).
                clearResult()
                tokens = [.fn(f), .const(.value(r)), .close]
            } else {
                tokens.append(.fn(f))
            }
        case .post(let p):
            startFromResult()
            if endsWithValue { tokens.append(.post(p)) }
        case .const(let c):
            startFresh()
            tokens.append(.const(c))
        case .rand:
            startFresh()
            tokens.append(.const(.value(Double.random(in: 0..<1))))
        case .memory(let m):
            switch m {
            case .clear: memory = 0
            case .add: if let v = currentValue { memory += v }
            case .subtract: if let v = currentValue { memory -= v }
            case .recall: startFresh(); tokens.append(.const(.value(memory)))
            }
        case .sign:
            if let r = result { result = -r; return }
            if case .num(let s)? = tokens.last {
                let flipped = s.hasPrefix("-") ? String(s.dropFirst()) : "-" + s
                if flipped.isEmpty { tokens.removeLast() } else { tokens[tokens.count - 1] = .num(flipped) }
            } else if !endsWithValue {
                tokens.append(.num("-"))
            }
        case .second:
            second.toggle()
        case .angle:
            radians.toggle()
        case .clear:
            if clearIsAll { reset(); return }
            if case .num(let s)? = tokens.popLast(), s.count > 1 { tokens.append(.num(String(s.dropLast()))) }
        case .equals:
            guard result == nil, !tokens.isEmpty else { return }
            tokens += Array(repeating: .close, count: openCount)
            let expr = expression
            guard let v = try? Calculator.evaluate(tokens, radians: radians), v.isFinite else {
                tokens = []; error = true; return
            }
            tokens = []
            result = v
            lastExpression = expr
            history.insert(HistoryItem(expression: expr, value: v), at: 0)
            if history.count > 50 { history.removeLast() }
        }
    }

    /// Puts a number from the history into the sum.
    mutating func insert(_ value: Double) {
        if error { reset() }
        startFresh()
        tokens.append(.const(.value(value)))
    }

    mutating func clearHistory() { history = [] }

    // MARK: Helpers

    private var endsWithValue: Bool {
        switch tokens.last {
        case .num(let s)?: return s != "-"
        case .close?, .post?, .const?: return true
        default: return false
        }
    }

    private var openCount: Int {
        tokens.reduce(0) { n, t in
            switch t { case .open, .fn: return n + 1; case .close: return n - 1; default: return n }
        }
    }

    private var currentValue: Double? {
        if let result { return result }
        guard let v = try? Calculator.evaluate(tokens, radians: radians), v.isFinite else { return nil }
        return v
    }

    private mutating func clearResult() { result = nil; lastExpression = "" }
    /// Typing a number after "=" starts a new sum.
    private mutating func startFresh() { if result != nil { tokens = []; clearResult() } }
    /// An operator after "=" carries on from the answer.
    private mutating func startFromResult() { if let r = result { tokens = [.const(.value(r))]; clearResult() } }

    private mutating func reset() { tokens = []; clearResult(); error = false }

    static func text(_ t: Tok) -> String {
        switch t {
        case .num(let s): return s
        case .open: return "("
        case .close: return ")"
        case .const(let c): return CalcKey.const(c).label(clearIsAll: false, radians: false)
        case .op(let o):
            switch o {
            case .add: return "+"; case .subtract: return "−"; case .multiply: return "×"; case .divide: return "÷"
            case .power: return "^"; case .root: return "ʸ√"; case .ee: return "E"
            }
        case .fn(let f):
            switch f {
            case .sqrt: return "√("; case .cbrt: return "∛("
            case .exp: return "e^("; case .pow10: return "10^("; case .pow2: return "2^("
            default: return CalcKey.fn(f).label(clearIsAll: false, radians: false) + "("
            }
        case .post(let p):
            switch p {
            case .square: return "²"; case .cube: return "³"; case .inverse: return "⁻¹"
            case .factorial: return "!"; case .percent: return "%"
            }
        }
    }

    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.maximumFractionDigits = 10
        f.decimalSeparator = "."
        return f
    }()

    static func format(_ v: Double) -> String {
        if !v.isFinite { return "Error" }
        if v == 0 { return "0" }
        if abs(v) >= 1e15 || abs(v) < 1e-9 {
            return String(format: "%.9g", v).replacingOccurrences(of: "e+", with: "e")
        }
        return formatter.string(from: NSNumber(value: v)) ?? "0"
    }

    // MARK: Evaluation

    static func evaluate(_ tokens: [Tok], radians: Bool) throws -> Double {
        var p = Parser(toks: tokens, radians: radians)
        return try p.parse()
    }

    /// Order of operations: + − < × ÷ (and 2π-style implied ×) < minus sign < ^ ʸ√ E < ² ! % < numbers, ( ), functions.
    private struct Parser {
        let toks: [Tok]
        let radians: Bool
        var i = 0

        struct V { var v: Double; var pct = false }
        struct Bad: Error {}

        init(toks: [Tok], radians: Bool) { self.toks = toks; self.radians = radians }

        var peek: Tok? { i < toks.count ? toks[i] : nil }

        mutating func parse() throws -> Double {
            let r = try expr()
            guard i == toks.count else { throw Bad() }
            return r.v
        }

        mutating func expr() throws -> V {
            var a = try term()
            while case .op(let o)? = peek, o == .add || o == .subtract {
                i += 1
                let b = try term()
                let rhs = b.pct ? a.v * b.v : b.v // 50+10% = 55, like the iPhone
                a = V(v: o == .add ? a.v + rhs : a.v - rhs)
            }
            return a
        }

        mutating func term() throws -> V {
            var a = try unary()
            while true {
                if case .op(let o)? = peek, o == .multiply || o == .divide {
                    i += 1
                    let b = try unary()
                    a = V(v: o == .multiply ? a.v * b.v : a.v / b.v)
                } else if startsValue {
                    a = V(v: a.v * (try unary()).v) // 2π, 3(4+1)
                } else {
                    return a
                }
            }
        }

        var startsValue: Bool {
            switch peek {
            case .num?, .const?, .open?, .fn?: return true
            default: return false
            }
        }

        mutating func unary() throws -> V {
            if case .op(.subtract)? = peek {
                i += 1
                var v = try unary()
                v.v = -v.v
                return v
            }
            return try power()
        }

        mutating func power() throws -> V {
            let base = try postfix()
            guard case .op(let o)? = peek, o == .power || o == .root || o == .ee else { return base }
            i += 1
            let x = try unary().v // right to left: 2^3^2 = 2^9
            switch o {
            case .power: return V(v: pow(base.v, x))
            case .root: return V(v: Parser.root(base.v, x))
            default: return V(v: base.v * pow(10, x))
            }
        }

        mutating func postfix() throws -> V {
            var v = try primary()
            while case .post(let p)? = peek {
                i += 1
                switch p {
                case .square: v = V(v: v.v * v.v)
                case .cube: v = V(v: v.v * v.v * v.v)
                case .inverse: v = V(v: 1 / v.v)
                case .factorial: v = V(v: Parser.factorial(v.v))
                case .percent: v = V(v: v.v / 100, pct: true)
                }
            }
            return v
        }

        mutating func primary() throws -> V {
            guard let t = peek else { throw Bad() }
            i += 1
            switch t {
            case .num(let s):
                guard let d = Double(s) else { throw Bad() }
                return V(v: d)
            case .const(let c):
                return V(v: c.value)
            case .open:
                let v = try expr()
                try closeParen()
                return V(v: v.v)
            case .fn(let f):
                let v = try expr()
                try closeParen()
                return V(v: apply(f, v.v))
            default:
                throw Bad()
            }
        }

        /// A missing ")" at the very end is fine; "=" closes it.
        mutating func closeParen() throws {
            if case .close? = peek { i += 1 } else if peek != nil { throw Bad() }
        }

        func apply(_ f: CalcFn, _ x: Double) -> Double {
            let k = radians ? 1 : Double.pi / 180
            // sin(180°) should be 0, not 1.2e-16.
            func snap(_ v: Double) -> Double { abs(v) < 1e-12 ? 0 : v }
            switch f {
            case .sin: return snap(Foundation.sin(x * k))
            case .cos: return snap(Foundation.cos(x * k))
            case .tan:
                if !radians && (x - 90).truncatingRemainder(dividingBy: 180) == 0 { return .nan }
                return snap(Foundation.tan(x * k))
            case .asin: return Foundation.asin(x) / k
            case .acos: return Foundation.acos(x) / k
            case .atan: return Foundation.atan(x) / k
            case .sinh: return Foundation.sinh(x)
            case .cosh: return Foundation.cosh(x)
            case .tanh: return Foundation.tanh(x)
            case .asinh: return Foundation.asinh(x)
            case .acosh: return Foundation.acosh(x)
            case .atanh: return Foundation.atanh(x)
            case .ln: return Foundation.log(x)
            case .log10: return Foundation.log10(x)
            case .log2: return Foundation.log2(x)
            case .sqrt: return Foundation.sqrt(x)
            case .cbrt: return Foundation.cbrt(x)
            case .exp: return Foundation.exp(x)
            case .pow10: return Foundation.pow(10, x)
            case .pow2: return Foundation.pow(2, x)
            }
        }

        /// x ʸ√ y: the y-th root of x (odd roots of negatives allowed).
        static func root(_ x: Double, _ y: Double) -> Double {
            if x < 0, y.truncatingRemainder(dividingBy: 2) == 1 || y.truncatingRemainder(dividingBy: 2) == -1 {
                return -Foundation.pow(-x, 1 / y)
            }
            return Foundation.pow(x, 1 / y)
        }

        static func factorial(_ x: Double) -> Double {
            guard x >= 0, x <= 170 else { return .nan }
            if x == x.rounded() { return (1...max(1, Int(x))).reduce(1.0) { $0 * Double($1) } }
            return tgamma(x + 1)
        }
    }
}
