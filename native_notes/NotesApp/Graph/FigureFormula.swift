import Foundation

// 図の命令（figure_add）で送られてくる式を読む。
// 計算は「関数のグラフ」と同じ FunctionExpression に任せ、ここでは v₀・g・t のような物理の文字を使えるようにする。
//
//   ・文字（vars で値を決めたもの）と、横軸の文字（t など）を、FunctionExpression が読める名前に置き換える。
//   ・「v = v₀ − gt」のように左辺が付いていてもよい（右辺だけを読む）。
//   ・sin などの後は括弧を付ける（「sin 2x」は sin2 × x とも読めるので、黙って違う線を描かないように断る）。

/// 図を作れなかった理由（日本語1行）。
struct FigureError: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}

/// 式の中で使える文字。
struct FigureNames: Equatable, Sendable {
    /// 値の決まった文字（v0 = 2・g = 1 など）。
    private(set) var values: [String: Double] = [:]
    /// 横軸の文字（x のほかに使えるもの。v-t グラフの t など）。
    var variable: String?

    init() {}

    init(_ raw: [String: Double]) throws {
        for (key, value) in raw {
            let name = Self.clean(key).filter { !$0.isWhitespace }
            guard let first = name.first, first.isLetter, name.count <= 12, name.allSatisfy({ $0.isLetter || $0.isNumber }) else {
                throw FigureError("文字の名前「\(key)」は使えません（v0・g のように、字で始まる英数字）")
            }
            guard name != "x", !Self.builtins.contains(name) else { throw FigureError("「\(key)」は決まった意味があるので、文字の名前に使えません") }
            guard value.isFinite else { throw FigureError("「\(key)」の値が数ではありません") }
            values[name] = value
        }
    }

    private static let builtins: [String] = FunctionExpression.Function.allCases.map(\.rawValue) + ["pi", "e", "π"]

    /// 全角・下付き・分数の字を直す（v₀ → v0、½ → 1/2）。² と ³ は累乗なので先に直す。
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "²", with: "^2").replacingOccurrences(of: "³", with: "^3")
            .replacingOccurrences(of: "½", with: "(1/2)")
            .precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{2044}", with: "/")
    }

    /// 横軸の文字を使う式（曲線・塗る境目）。
    func formula(_ text: String) throws -> FunctionExpression { try parse(text, usesVariable: true) }

    /// 1つの数になる式（点の座標・範囲）。「v0/g」のように書ける。
    func value(_ text: String) throws -> Double {
        let v = try parse(text, usesVariable: false).evaluate(0)
        guard v.isFinite else { throw FigureError("「\(text)」が数になりません") }
        return v
    }

    private func parse(_ text: String, usesVariable: Bool) throws -> FunctionExpression {
        var body = Self.clean(text)
        if let equal = body.lastIndex(of: "=") {
            let left = body[..<equal].trimmingCharacters(in: .whitespaces)
            if usesVariable, left == "x" || left == variable {
                throw FigureError("「\(text)」は縦の線なので、f ではなく line で2点を書いてください")
            }
            body = String(body[body.index(after: equal)...])
        }

        // 同じ字数なら、横軸の文字 → 値の決まった文字 → 決まった名前の順に当てる。
        var names: [(name: String, kind: Kind)] = []
        if usesVariable { names += [("x", .variable)] + (variable.map { [($0, .variable)] } ?? []) }
        names += values.keys.sorted().map { ($0, .value) }
        names += Self.builtins.map { ($0, $0 == "e" || $0 == "pi" || $0 == "π" ? .constant : .function) }

        let chars = Array(body)
        var out = ""
        var letters: [String: String] = [:]
        var i = 0
        while i < chars.count {
            guard chars[i].isLetter else {
                out.append(chars[i])
                i += 1
                continue
            }
            var best: (name: String, kind: Kind)?
            for candidate in names where candidate.name.count > (best?.name.count ?? 0) && chars[i...].starts(with: candidate.name) {
                best = candidate
            }
            guard let best else {
                let name = String(chars[i...].prefix { $0.isLetter || $0.isNumber })
                throw FigureError("「\(text)」の「\(name)」の値が決まっていません（vars に入れてください。使える関数: \(Self.functionList)）")
            }
            i += best.name.count
            switch best.kind {
            case .variable: out += "(x)"
            case .constant: out += "(\(best.name))"
            case .function:
                guard chars[i...].first(where: { !$0.isWhitespace }) == "(" else {
                    throw FigureError("「\(text)」の \(best.name) の後は括弧を付けてください（\(best.name)(2x) のように）")
                }
                out += best.name
            case .value:
                if letters[best.name] == nil {
                    guard letters.count < FunctionExpression.parameterNames.count else { throw FigureError("「\(text)」は文字が多すぎます") }
                    letters[best.name] = FunctionExpression.parameterNames[letters.count]
                }
                out += "(\(letters[best.name] ?? ""))"
            }
        }
        do {
            var expression = try FunctionExpression(parsing: out)
            for (name, letter) in letters { expression.parameterValues[letter] = values[name] }
            return expression
        } catch let e as FunctionExpression.ParseError {
            throw FigureError("式「\(text)」を読めません: \(e.message)")
        }
    }

    private enum Kind { case variable, value, constant, function }
    private static let functionList = FunctionExpression.Function.allCases.map(\.rawValue).joined(separator: " ")
}
