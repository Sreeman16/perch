import CoreMediaIO
import SwiftUI

struct CalculatorTab: View {
    @State private var sum = ""
    @State private var past: [(String, String)] = []
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $sum, prompt: Text("80 + 10%").foregroundStyle(Look.dim)).textFieldStyle(.plain).font(
                .system(size: 26, weight: .medium)
            ).focused($focused).accessibilityLabel("Sum")
                .onSubmit {
                    if let v = Calc.value(sum) {
                        let t = Calc.text(v)
                        past.insert((sum, t), at: 0)
                        past = Array(past.prefix(20))
                        copy(t)
                        sum = t
                    }
                }
            Text(Calc.value(sum).map(Calc.text) ?? " ").font(.system(size: 40, weight: .semibold)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.5)
            Text("Return copies the answer").font(.system(size: 12)).foregroundStyle(Look.dim)
            Rows {
                ForEach(Array(past.enumerated()), id: \.offset) { _, p in
                    Row(action: { copy(p.1) }) {
                        Text(p.0).foregroundStyle(Look.dim).lineLimit(1)
                        Spacer()
                        Text(p.1).monospacedDigit()
                    }
                }
            }
        }
        .padding(.horizontal, 6).onAppear { focused = true }
    }
    private func copy(_ s: String) {
        let b = NSPasteboard.general
        b.clearContents()
        b.setString(s, forType: .string)
    }
}

enum Calc {
    /// Works out a sum, or nil if it isn't one. "20% of 80" and "80 + 10%" work the way people mean them.
    static func value(_ s: String) -> Double? {
        var p = Parser(
            Array(
                s.lowercased().replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(
                    of: "−", with: "-"
                ).replacingOccurrences(of: "of", with: "*").filter { !$0.isWhitespace && $0 != "," }))
        guard let v = p.sum(), p.i == p.c.count, v.isFinite else { return nil }
        return v
    }
    static func text(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 8
        return abs(v) >= 1e15 ? String(v) : f.string(from: v as NSNumber) ?? "\(v)"
    }
    static func looksLikeSum(_ s: String) -> Bool { s.contains(where: \.isNumber) && (s.contains { "+-*/^%×÷(".contains($0) }) }

    private struct Parser {
        let c: [Character]
        var i = 0, depth = 0
        init(_ c: [Character]) { self.c = c }
        var at: Character? { i < c.count ? c[i] : nil }
        mutating func eat(_ x: Character) -> Bool {
            if at == x {
                i += 1
                return true
            }
            return false
        }
        mutating func sum() -> Double? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 60, var v = product() else { return nil }
            while let o = at, o == "+" || o == "-" {
                i += 1
                let from = i
                guard var r = product() else { return nil }
                // "80 + 10%" adds ten percent of 80.
                if i > from, c[i - 1] == "%", !c[from..<i].contains(where: { "*/".contains($0) }) { r *= v }
                v = o == "+" ? v + r : v - r
            }
            return v
        }
        mutating func product() -> Double? {
            guard var v = signed() else { return nil }
            while let o = at {
                if o == "*" || o == "/" {
                    i += 1
                    guard let r = signed() else { return nil }
                    v = o == "*" ? v * r : v / r
                } else if o == "(" {
                    guard let r = signed() else { return nil }
                    v *= r
                } else {
                    break
                }
            }
            return v
        }
        mutating func signed() -> Double? {
            var n = 1.0
            while let o = at, o == "-" || o == "+" {
                if o == "-" { n = -n }
                i += 1
            }
            guard let v = power() else { return nil }
            return n * v
        }
        mutating func power() -> Double? {
            guard var v = atom() else { return nil }
            while eat("%") { v /= 100 }
            if eat("^") {
                guard let e = signed() else { return nil }
                v = pow(v, e)
            }
            return v
        }
        mutating func atom() -> Double? {
            if eat("(") {
                guard let v = sum(), eat(")") else { return nil }
                return v
            }
            var s = ""
            if let a = at, a.isASCII, a.isLetter {
                while let a = at, a.isASCII, a.isLetter {
                    s.append(a)
                    i += 1
                }
                if s == "pi" { return .pi }
                if s == "e" { return M_E }
                let f: [String: (Double) -> Double] = [
                    "sqrt": { $0.squareRoot() }, "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) }, "ln": { log($0) },
                    "log": { log10($0) }, "abs": { abs($0) }, "round": { $0.rounded() },
                ]
                guard let g = f[s], eat("("), let v = sum(), eat(")") else { return nil }
                return g(v)
            }
            while let a = at, a.isASCII, a.isNumber || a == "." {
                s.append(a)
                i += 1
            }
            return Double(s)
        }
    }
}
