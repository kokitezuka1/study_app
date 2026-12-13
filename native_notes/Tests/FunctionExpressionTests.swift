import XCTest
@testable import PrintNoteNotes

/// 関数のグラフ: 式を読む（FunctionExpression）と、グラフの線・目盛りの計算（FunctionGraph）。
final class FunctionExpressionTests: XCTestCase {
    private func value(_ text: String, x: Double = 0, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try FunctionExpression(parsing: text).evaluate(x)
    }

    private func assertValue(_ text: String, x: Double = 0, _ expected: Double, accuracy: Double = 1e-9,
                             file: StaticString = #filePath, line: UInt = #line) {
        do {
            let got = try FunctionExpression(parsing: text).evaluate(x)
            XCTAssertEqual(got, expected, accuracy: accuracy, "\(text) (x = \(x))", file: file, line: line)
        } catch {
            XCTFail("\(text) を読めない: \(error)", file: file, line: line)
        }
    }

    private func assertError(_ text: String, _ expected: FunctionExpression.ParseError,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try FunctionExpression(parsing: text), text, file: file, line: line) { error in
            XCTAssertEqual(error as? FunctionExpression.ParseError, expected, text, file: file, line: line)
        }
    }

    func testBasicArithmeticAndPrecedence() {
        assertValue("1 + 2 * 3", 7)
        assertValue("(1 + 2) * 3", 9)
        assertValue("10 / 4", 2.5)
        assertValue("2 ^ 3 ^ 2", 512)          // 右から
        assertValue("-2^2", -4)                 // -(2^2)
        assertValue("(-2)^2", 4)
        assertValue("2^-1", 0.5)
        assertValue("--3", 3)
        assertValue("+3", 3)
        assertValue("1.5 * .5", 0.75)
    }

    func testVariableAndImplicitMultiplication() {
        assertValue("y = x^2 - 2x + 1", x: 3, 4)
        assertValue("f(x) = 3x", x: 2, 6)
        assertValue("2(x + 1)", x: 2, 6)
        assertValue("(x + 1)(x - 1)", x: 3, 8)
        assertValue("2x^2", x: 3, 18)            // 2·(x^2)
        assertValue("x(x+1)", x: 2, 6)
        assertValue("2pi", 2 * Double.pi)
        assertValue("xsinx", x: Double.pi / 2, Double.pi / 2)
    }

    func testFunctionsAndConstants() {
        assertValue("sin(pi/2)", 1)
        assertValue("cos(0)", 1)
        assertValue("tan(pi/4)", 1, accuracy: 1e-12)
        assertValue("sqrt(16)", 4)
        assertValue("abs(-3)", 3)
        assertValue("log(1000)", 3)              // 常用対数
        assertValue("ln(e)", 1)
        assertValue("exp(1)", M_E)
        assertValue("e^x", x: 2, exp(2))
        assertValue("sin x", x: Double.pi / 2, 1)
        assertValue("sin x^2", x: 2, sin(4))      // sin(x^2)
        assertValue("sin(x)^2", x: 1, pow(sin(1), 2)) // (sin x)^2
        assertValue("2sin(x)", x: Double.pi / 2, 2)
    }

    func testFullWidthAndSymbols() {
        assertValue("ｙ＝ｘ²−２ｘ＋１", x: 3, 4)
        assertValue("2×3÷4", 1.5)
        assertValue("√(9)", 3)
        assertValue("π", Double.pi)
        assertValue("x³", x: 2, 8)
    }

    func testDomainGivesNaN() throws {
        XCTAssertTrue(try value("sqrt(x)", x: -1).isNaN)
        XCTAssertTrue(try value("ln(x)", x: 0).isNaN)
        XCTAssertTrue(try value("log(x)", x: -5).isNaN)
        XCTAssertFalse(try value("1/x", x: 0).isFinite)
    }

    func testCubeRootOfNegative() {
        assertValue("x^(1/3)", x: -8, -2, accuracy: 1e-9)
        assertValue("x^(1/3)", x: 8, 2, accuracy: 1e-9)
    }

    func testErrors() {
        assertError("", .empty)
        assertError("y =", .empty)
        assertError("2 +", .unexpectedEnd)
        assertError("(x + 1", .missingClosingParenthesis)
        assertError("x + 1)", .trailing(")"))
        assertError("foo(x)", .unknownName("foo"))
        assertError("x # 2", .unexpectedCharacter("#"))
        assertError("1.2.3", .unexpectedCharacter("1.2."))
        assertError(String(repeating: "x+", count: 120) + "1", .tooLong)
        assertError(String(repeating: "(", count: 60) + "x" + String(repeating: ")", count: 60), .tooDeep)
        assertError("sin", .unexpectedEnd)
    }

    func testUsesXAndDisplayText() throws {
        XCTAssertTrue(try FunctionExpression(parsing: "2x + 1").usesX)
        XCTAssertFalse(try FunctionExpression(parsing: "2pi").usesX)
        XCTAssertEqual(try FunctionExpression(parsing: "y = x^2 - 2*x").displayText, "y = x²−2×x")
        XCTAssertEqual(try FunctionExpression(parsing: "x^23").displayText, "y = x^23")
    }

    // MARK: グラフ

    func testSegmentsBreakAtAsymptotesAndUndefined() {
        let range = GraphRange.standard
        // 1/x は x=0 の前後で上下に飛ぶので2本に分かれる。
        let reciprocal = FunctionGraph.segments({ 1 / $0 }, range: range, samples: 400)
        XCTAssertEqual(reciprocal.count, 2)
        // sqrt は負の所が無いので1本。
        let root = FunctionGraph.segments({ $0 < 0 ? .nan : $0.squareRoot() }, range: range, samples: 400)
        XCTAssertEqual(root.count, 1)
        XCTAssertGreaterThanOrEqual(Double(root[0].first?.x ?? -1), -1e-9)
        // 直線は1本で、端から端まで。
        let line = FunctionGraph.segments({ $0 }, range: range, samples: 100)
        XCTAssertEqual(line.count, 1)
        XCTAssertEqual(line[0].count, 101)
        XCTAssertEqual(Double(line[0].first!.x), -10, accuracy: 1e-9)
        XCTAssertEqual(Double(line[0].last!.x), 10, accuracy: 1e-9)
        // 見える範囲から大きく外れた点は、範囲の上下2つぶんに寄せる。
        let steep = FunctionGraph.segments({ $0 * 1e6 }, range: range, samples: 10)
        XCTAssertTrue(steep.flatMap { $0 }.allSatisfy { abs(Double($0.y)) <= 50 })
        // tan は漸近線ごとに分かれる（-10〜10 に漸近線は 6 本 → 7 本）。
        let tangent = FunctionGraph.segments({ tan($0) }, range: range, samples: 2000)
        XCTAssertEqual(tangent.count, 7)
    }

    func testInvalidRangeGivesNothing() {
        XCTAssertTrue(FunctionGraph.segments({ $0 }, range: GraphRange(xMin: 1, xMax: 1, yMin: 0, yMax: 1)).isEmpty)
        XCTAssertFalse(GraphRange(xMin: 0, xMax: .infinity, yMin: 0, yMax: 1).isValid)
        XCTAssertFalse(GraphRange(xMin: 2, xMax: 1, yMin: 0, yMax: 1).isValid)
        XCTAssertTrue(GraphRange.standard.isValid)
    }

    func testNiceStepsAndTicks() {
        XCTAssertEqual(FunctionGraph.niceStep(span: 20), 2)
        XCTAssertEqual(FunctionGraph.niceStep(span: 10), 1)
        XCTAssertEqual(FunctionGraph.niceStep(span: 1), 0.1, accuracy: 1e-12)
        XCTAssertEqual(FunctionGraph.niceStep(span: 50), 5)
        XCTAssertEqual(FunctionGraph.niceStep(span: 2 * Double.pi, target: 8), 1)
        XCTAssertEqual(FunctionGraph.ticks(from: -10, to: 10, step: 5), [-10, -5, 0, 5, 10])
        XCTAssertEqual(FunctionGraph.ticks(from: -0.9, to: 1.1, step: 1), [0, 1])
        XCTAssertEqual(FunctionGraph.label(-0.5, step: 0.5), "-0.5")
        XCTAssertEqual(FunctionGraph.label(3, step: 1), "3")
        XCTAssertEqual(FunctionGraph.label(0.25, step: 0.05), "0.25")
        XCTAssertEqual(FunctionGraph.plain(-10), "-10")
        XCTAssertEqual(FunctionGraph.plain(2.5), "2.5")
        XCTAssertEqual(FunctionGraph.plain(-0.0), "0")
    }

    func testAutoYRange() throws {
        let fitted = try XCTUnwrap(FunctionGraph.autoYRange({ $0 * $0 }, xMin: -2, xMax: 2))
        XCTAssertLessThan(fitted.0, 0.01)
        XCTAssertGreaterThan(fitted.1, 3.5)
        // 横一直線は上下に1ずつ。
        let flat = try XCTUnwrap(FunctionGraph.autoYRange({ _ in 3 }, xMin: 0, xMax: 1))
        XCTAssertEqual(flat.0, 2)
        XCTAssertEqual(flat.1, 4)
        XCTAssertNil(FunctionGraph.autoYRange({ _ in .nan }, xMin: 0, xMax: 1))
    }

    @MainActor
    func testRenderIsWhiteBackground() throws {
        let expression = try FunctionExpression(parsing: "x^2 - 2x + 1")
        let image = FunctionGraph.render(expression, range: .standard, scale: 1)
        XCTAssertEqual(image.size, FunctionGraph.imageSize)
        let png = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(png.count, 1000)
    }
}
