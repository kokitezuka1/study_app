import Foundation

// 関数の式（y = x^2 - 2x + 1 など）を読んで、x の値から y を計算する。
// 打った文字を NSExpression などで実行せず、ここで1文字ずつ読む（読めるのは下の文法だけ）。
//
//   式     := 項 (('+' | '-') 項)*
//   項     := 単項 (('*' | '/') 単項 | 省略した掛け算 累乗)*      2x・3(x+1)・(x+1)(x-1)・x sin x
//   単項   := ('+' | '-') 単項 | 累乗                                -x^2 は -(x^2)
//   累乗   := 基本 ('^' 単項)?                                       右から（2^3^2 = 2^9）・x^-1 も読む
//   基本   := 数 | x | pi | e | 文字 | '(' 式 ')' | 関数 ('(' 式 ')' | 累乗)  sin x = sin(x)
//   文字   := a b c d h k m n p q r s t（GeoGebra のように、スライダーで動かす数。値は parameterValues）
//   関数   := sin cos tan sqrt abs log（常用対数） ln exp
//
// 今のアプリ（function_graph_service.dart の _ExpressionParser）と同じ関数を読む。

/// 読んだ式。evaluate で x の値から y を計算する（定義されない所は NaN）。
struct FunctionExpression: Equatable, Sendable {
    /// 読みやすく整えた式（「y = 」は付けない）。
    let source: String
    fileprivate let root: Node
    /// 式に出てくる文字（a・b など。出てきた順）。
    let parameters: [String]
    /// 文字の今の値（無い文字は 1）。スライダーで変える。
    var parameterValues: [String: Double] = [:]

    /// 文字として使える名前（x・e は使わない。i・l・o なども数字や関数と紛らわしいので使わない）。
    static let parameterNames: [String] = ["a", "b", "c", "d", "h", "k", "m", "n", "p", "q", "r", "s", "t"]

    /// 長すぎる式は読まない（安全のため）。
    static let maxLength = 200
    /// 括弧などの入れ子の深さの上限。
    static let maxDepth = 48

    enum ParseError: Error, Equatable {
        case empty
        case tooLong
        case tooDeep
        case unexpectedCharacter(String)
        case unknownName(String)
        case missingClosingParenthesis
        case unexpectedEnd
        case trailing(String)

        /// 画面に出す説明。
        var message: String {
            switch self {
            case .empty: "式を入れてください"
            case .tooLong: "式が長すぎます（\(FunctionExpression.maxLength)文字まで）"
            case .tooDeep: "括弧が深すぎます"
            case .unexpectedCharacter(let c): "「\(c)」は使えません"
            case .unknownName(let name): "「\(name)」は知らない名前です（使えるのは x・pi・e、文字 a b c d h k m n p q r s t と sin cos tan sqrt abs log ln exp）"
            case .missingClosingParenthesis: "閉じ括弧「)」が足りません"
            case .unexpectedEnd: "式が途中で終わっています"
            case .trailing(let rest): "「\(rest)」から先を読めません"
            }
        }
    }

    enum Function: String, CaseIterable, Sendable {
        case sin, cos, tan, sqrt, abs, log, ln, exp

        func apply(_ v: Double) -> Double {
            switch self {
            case .sin: mathSin(v)
            case .cos: mathCos(v)
            case .tan: mathTan(v)
            case .sqrt: v < 0 ? .nan : mathSqrt(v)
            case .abs: mathAbs(v)
            case .log: v <= 0 ? .nan : mathLog10(v)
            case .ln: v <= 0 ? .nan : mathLn(v)
            case .exp: mathExp(v)
            }
        }
    }

    fileprivate indirect enum Node: Equatable, Sendable {
        case number(Double)
        case variable
        case parameter(String)
        case negate(Node)
        case add(Node, Node)
        case subtract(Node, Node)
        case multiply(Node, Node)
        case divide(Node, Node)
        case power(Node, Node)
        case call(Function, Node)

        func value(_ x: Double, _ p: [String: Double]) -> Double {
            switch self {
            case .number(let n): n
            case .variable: x
            case .parameter(let name): p[name] ?? 1
            case .negate(let a): -a.value(x, p)
            case .add(let a, let b): a.value(x, p) + b.value(x, p)
            case .subtract(let a, let b): a.value(x, p) - b.value(x, p)
            case .multiply(let a, let b): a.value(x, p) * b.value(x, p)
            case .divide(let a, let b): a.value(x, p) / b.value(x, p)
            case .power(let a, let b): FunctionExpression.power(a.value(x, p), b.value(x, p))
            case .call(let f, let a): f.apply(a.value(x, p))
            }
        }

        func collectParameters(into list: inout [String]) {
            switch self {
            case .parameter(let name): if !list.contains(name) { list.append(name) }
            case .number, .variable: break
            case .negate(let a), .call(_, let a): a.collectParameters(into: &list)
            case .add(let a, let b), .subtract(let a, let b), .multiply(let a, let b),
                 .divide(let a, let b), .power(let a, let b):
                a.collectParameters(into: &list)
                b.collectParameters(into: &list)
            }
        }

        var usesX: Bool {
            switch self {
            case .number, .parameter: false
            case .variable: true
            case .negate(let a), .call(_, let a): a.usesX
            case .add(let a, let b), .subtract(let a, let b), .multiply(let a, let b),
                 .divide(let a, let b), .power(let a, let b): a.usesX || b.usesX
            }
        }
    }

    /// 式を読む。「y =」「f(x) =」は前に付いていてもよい。全角の文字・×÷・²³・π・√ も読む。
    init(parsing text: String) throws {
        let normalized = Self.normalize(text)
        guard !normalized.isEmpty else { throw ParseError.empty }
        guard normalized.count <= Self.maxLength else { throw ParseError.tooLong }
        let tokens = try Tokenizer.tokens(normalized)
        var parser = Parser(tokens: tokens)
        let node = try parser.parseAll()
        source = normalized
        root = node
        var names: [String] = []
        node.collectParameters(into: &names)
        parameters = names
    }

    /// x のときの y。定義されない所（√ の中が負・0 で割る など）は NaN か ±∞。文字は parameterValues の値。
    func evaluate(_ x: Double) -> Double { root.value(x, parameterValues) }

    /// 文字の今の値の説明（「a = 2, b = −1」）。文字が無ければ空。
    var parameterSummary: String {
        parameters.map { "\($0) = \(FunctionGraph.plain(parameterValues[$0] ?? 1).replacingOccurrences(of: "-", with: "−"))" }
            .joined(separator: ", ")
    }

    /// x を含むか（含まない式は横一直線）。
    var usesX: Bool { root.usesX }

    /// 画面に出す形（「y = x² − 2x + 1」のように見せる）。
    var displayText: String {
        "y = " + source
            .replacingOccurrences(of: #"\^2(?![0-9.])"#, with: "²", options: .regularExpression)
            .replacingOccurrences(of: #"\^3(?![0-9.])"#, with: "³", options: .regularExpression)
            .replacingOccurrences(of: "*", with: "×")
            .replacingOccurrences(of: "-", with: "−")
    }

    /// 累乗。負の数の分数乗（(-8)^(1/3) など）は、奇数分の1なら実数の根を返す。
    static func power(_ base: Double, _ exponent: Double) -> Double {
        let p = mathPow(base, exponent)
        guard p.isNaN, base < 0, exponent.isFinite, exponent != 0 else { return p }
        // 1/3・1/5 など、1 ÷ 奇数 に近い指数だけ実数の根にする。
        let inverse = 1 / exponent
        let rounded = inverse.rounded()
        guard abs(inverse - rounded) < 1e-9, Int(rounded) % 2 != 0 else { return p }
        return -mathPow(-base, exponent)
    }

    /// 打った文字を、読める形に揃える（空白を取り、小文字にし、全角や記号を直し、「y =」を外す）。
    static func normalize(_ text: String) -> String {
        // ²・³ は、全角を半角にする変換（NFKC）で「2」「3」になってしまうので先に直す。
        var s = text.replacingOccurrences(of: "²", with: "^2").replacingOccurrences(of: "³", with: "^3")
        s = s.precomposedStringWithCompatibilityMapping.lowercased()
        let replacements: [(String, String)] = [
            ("−", "-"), ("–", "-"), ("—", "-"), ("ー", "-"), ("×", "*"), ("·", "*"), ("⋅", "*"), ("÷", "/"),
            ("π", "pi"), ("√", "sqrt"),
        ]
        for (from, to) in replacements {
            s = s.replacingOccurrences(of: from, with: to)
        }
        s = s.filter { !$0.isWhitespace }
        for prefix in ["y=", "f(x)="] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        return s
    }
}

// MARK: - 字句（数・名前・記号に分ける）

private enum Token: Equatable {
    case number(Double)
    case name(String)
    case symbol(Character)
}

private enum Tokenizer {
    /// 名前として読めるもの（長いものから試す: exp を e・x・p にしない）。
    static let names: [String] = (["pi", "x", "e"] + FunctionExpression.Function.allCases.map(\.rawValue)
        + FunctionExpression.parameterNames)
        .sorted { $0.count > $1.count }

    static func tokens(_ s: String) throws -> [Token] {
        let chars = Array(s)
        var tokens: [Token] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isASCII, c.isNumber || c == "." {
                var j = i
                var seenDot = false
                while j < chars.count, chars[j].isASCII, chars[j].isNumber || (chars[j] == "." && !seenDot) {
                    if chars[j] == "." { seenDot = true }
                    j += 1
                }
                let text = String(chars[i..<j])
                // 1.2.3 のような数は読まない。
                if j < chars.count, chars[j] == "." {
                    throw FunctionExpression.ParseError.unexpectedCharacter(String(chars[i...j]))
                }
                guard let value = Double(text), value.isFinite else {
                    throw FunctionExpression.ParseError.unexpectedCharacter(text)
                }
                tokens.append(.number(value))
                i = j
            } else if c.isASCII, c.isLetter {
                // 続いた英字を、知っている名前に左から分ける（xsinx → x・sin・x、2pix → 2・pi・x）。
                var j = i
                while j < chars.count, chars[j].isASCII, chars[j].isLetter { j += 1 }
                let word = String(chars[i..<j])
                var rest = Substring(word)
                while !rest.isEmpty {
                    guard let name = names.first(where: { rest.hasPrefix($0) }) else {
                        throw FunctionExpression.ParseError.unknownName(String(rest))
                    }
                    tokens.append(.name(name))
                    rest = rest.dropFirst(name.count)
                }
                i = j
            } else if "+-*/^()".contains(c) {
                tokens.append(.symbol(c))
                i += 1
            } else {
                throw FunctionExpression.ParseError.unexpectedCharacter(String(c))
            }
        }
        return tokens
    }
}

// MARK: - 構文（再帰下降）

private struct Parser {
    let tokens: [Token]
    var index = 0
    var depth = 0

    init(tokens: [Token]) {
        self.tokens = tokens
    }

    private var current: Token? { index < tokens.count ? tokens[index] : nil }

    private func isSymbol(_ c: Character) -> Bool { current == .symbol(c) }

    mutating func parseAll() throws -> FunctionExpression.Node {
        guard !tokens.isEmpty else { throw FunctionExpression.ParseError.empty }
        let node = try expression()
        if index < tokens.count {
            if isSymbol(")") { throw FunctionExpression.ParseError.trailing(")") }
            throw FunctionExpression.ParseError.trailing(Self.text(of: tokens[index...]))
        }
        return node
    }

    private static func text(of slice: ArraySlice<Token>) -> String {
        slice.prefix(6).map { token in
            switch token {
            case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
            case .name(let s): s
            case .symbol(let c): String(c)
            }
        }.joined()
    }

    private mutating func enter() throws {
        depth += 1
        if depth > FunctionExpression.maxDepth { throw FunctionExpression.ParseError.tooDeep }
    }

    private mutating func leave() { depth -= 1 }

    private mutating func expression() throws -> FunctionExpression.Node {
        try enter()
        defer { leave() }
        var left = try term()
        while isSymbol("+") || isSymbol("-") {
            let plus = isSymbol("+")
            index += 1
            let right: FunctionExpression.Node = try term()
            left = plus ? .add(left, right) : .subtract(left, right)
        }
        return left
    }

    private mutating func term() throws -> FunctionExpression.Node {
        var left = try unary()
        while let token = current {
            if token == .symbol("*") || token == .symbol("/") {
                index += 1
                let right = try unary()
                left = token == .symbol("*") ? .multiply(left, right) : .divide(left, right)
            } else if startsPrimary(token) {
                // 省略した掛け算（2x・3(x+1)・(x+1)(x-1)・2sin x）。符号では始まらないので累乗から読む。
                let right = try power()
                left = .multiply(left, right)
            } else {
                break
            }
        }
        return left
    }

    private func startsPrimary(_ token: Token) -> Bool {
        switch token {
        case .number, .name: true
        case .symbol(let c): c == "("
        }
    }

    private mutating func unary() throws -> FunctionExpression.Node {
        if isSymbol("+") {
            index += 1
            try enter()
            defer { leave() }
            return try unary()
        }
        if isSymbol("-") {
            index += 1
            try enter()
            defer { leave() }
            let inner = try unary()
            return .negate(inner)
        }
        return try power()
    }

    private mutating func power() throws -> FunctionExpression.Node {
        let base = try primary()
        guard isSymbol("^") else { return base }
        index += 1
        try enter()
        defer { leave() }
        // 指数は右から（2^3^2 = 2^(3^2)）。x^-1 のように符号も読む。
        let exponent = try unary()
        return .power(base, exponent)
    }

    private mutating func primary() throws -> FunctionExpression.Node {
        guard let token = current else { throw FunctionExpression.ParseError.unexpectedEnd }
        switch token {
        case .number(let n):
            index += 1
            return .number(n)
        case .symbol("("):
            index += 1
            let inner = try expression()
            guard isSymbol(")") else {
                throw current == nil ? FunctionExpression.ParseError.missingClosingParenthesis
                    : FunctionExpression.ParseError.trailing(Self.text(of: tokens[index...]))
            }
            index += 1
            return inner
        case .symbol(let c):
            throw c == ")" ? FunctionExpression.ParseError.unexpectedCharacter(")")
                : FunctionExpression.ParseError.unexpectedCharacter(String(c))
        case .name(let name):
            index += 1
            switch name {
            case "x": return .variable
            case _ where FunctionExpression.parameterNames.contains(name): return .parameter(name)
            case "pi": return .number(Double.pi)
            case "e": return .number(M_E)
            default:
                guard let function = FunctionExpression.Function(rawValue: name) else {
                    throw FunctionExpression.ParseError.unknownName(name)
                }
                try enter()
                defer { leave() }
                // sin(x) は括弧の中だけ（sin(x)^2 は (sin x)^2）。sin x は次の累乗まで（sin x^2 = sin(x^2)）。
                guard current != nil else { throw FunctionExpression.ParseError.unexpectedEnd }
                let argument: FunctionExpression.Node
                if isSymbol("(") {
                    argument = try primary()
                } else {
                    argument = try power()
                }
                return .call(function, argument)
            }
        }
    }
}


// MARK: - 計算（関数の名前 sin などが enum の case と重なるので、ファイルの外側の名前で呼ぶ）

private func mathSin(_ v: Double) -> Double { sin(v) }
private func mathCos(_ v: Double) -> Double { cos(v) }
private func mathTan(_ v: Double) -> Double { tan(v) }
private func mathSqrt(_ v: Double) -> Double { v.squareRoot() }
private func mathAbs(_ v: Double) -> Double { Swift.abs(v) }
private func mathLog10(_ v: Double) -> Double { log10(v) }
private func mathLn(_ v: Double) -> Double { log(v) }
private func mathExp(_ v: Double) -> Double { exp(v) }
private func mathPow(_ a: Double, _ b: Double) -> Double { pow(a, b) }
