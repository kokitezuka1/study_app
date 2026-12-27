import CoreGraphics
import XCTest
@testable import PrintNoteNotes

/// 秘書の命令 figure_add（式と点から図を描いて貼る）: 式の読み方・置き方・1回で保存・元に戻す。
/// 文字の大きさと絵はにせもの（本物の見た目は、端末かシミュレーターで見る）。
@MainActor
final class SecretaryFigureTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_797_044_400)
    private var imageDir: URL!

    override func setUp() async throws {
        imageDir = FileManager.default.temporaryDirectory.appendingPathComponent("figure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: imageDir)
    }

    // MARK: 用意

    /// 投げ上げ・投げ下ろしの v-t グラフ3枚（この命令で描きたいものの見本）。
    nonisolated static let throwFigures = """
    [{"at":[0.09,0.1,0.5],"vars":{"v0":2,"g":1},"axes":["t","v"],"x":[0,4.6],"y":[-2.5,2.4],"yt":[["-v0","−v₀"],["v0","v₀"]],
      "draw":[{"f":"v0-g t","on":[0,"v0/g"],"fill":"blue"},{"f":"v0-g t","on":["v0/g",4],"fill":"red"},{"f":"v0-g t","on":[0,4]},
        {"line":[[4,0],[4,"-v0"]],"w":0.5},{"text":"傾き −g","at":[1,1],"side":"ur"},{"text":"t=v₀/g（最高点）","at":[2,0],"side":"ur","s":0.8},
        {"text":"上がった分","at":[0.65,0.55],"c":"blue","s":0.8},{"text":"下がった分","at":[3.35,-0.5],"c":"red","s":0.8}]},
     {"at":[0.58,0.12,0.32],"vars":{"v":1.2,"g":0.5},"axes":["t","v"],"x":[0,4.4],"y":[-2.4,1.4],"yt":[["v","v₀"]],
      "draw":[{"poly":[[0,0],[4,0],[4,"v"],[0,"v"]],"fill":"blue","c":"blue"},{"f":"-g t","on":[0,4],"fill":"red","c":"red"},
        {"line":[[4,0],[4,-2]],"c":"red"},{"text":"v₀t","at":[2,0.6],"c":"blue"},{"text":"½gt²","at":[3,-0.45],"c":"red"},
        {"text":"−gt","at":[4,-1],"side":"r","c":"red"},{"text":"傾き −g","at":[1.5,-1],"side":"dl","c":"red","s":0.9}]},
     {"at":[0.08,0.33,0.32],"vars":{"v0":1.2,"g":0.5},"axes":["t","v"],"x":[0,4.4],"y":[0,3.4],"yt":[["v0","v₀"]],
      "draw":[{"poly":[[0,0],[4,0],[4,"v0"],[0,"v0"]],"fill":"blue","c":"blue"},{"f":"v0+g t","to":"v0","on":[0,4],"fill":"red","c":"red"},
        {"line":[[4,"v0"],[4,3.2]],"c":"red"},{"text":"v₀t","at":[2,0.6],"c":"blue"},{"text":"½gt²","at":[3,1.7],"c":"red"},
        {"text":"gt","at":[4,2.2],"side":"r","c":"red"},{"text":"傾き ＋g","at":[2,2.2],"side":"ul","c":"red","s":0.9}]}]
    """

    nonisolated private static func size(_ text: FigureText) -> CGSize {
        let count = text.runs.reduce(0) { $0 + $1.text.count }
        return CGSize(width: Double(count) * text.size * 0.7, height: text.size * 1.2)
    }

    private func json(_ text: String) throws -> SecretaryJSON {
        try XCTUnwrap(SecretaryJSON.parse(Data(text.utf8)), "JSON が読めない")
    }

    private func figure(_ text: String) throws -> Figure {
        try SecretaryFigureActions.figure(try XCTUnwrap(try json(text).object))
    }

    private func drawing(_ text: String, width: Double = 500, height: Double? = nil) throws -> FigureDrawing {
        try FigureLayout.drawing(try figure(text), width: width, height: height, measure: Self.size)
    }

    private func message(_ text: String) -> String {
        do {
            _ = try drawing(text)
            return ""
        } catch {
            return (error as? FigureError)?.message ?? "\(error)"
        }
    }

    private struct Env {
        var repo: InMemorySecretaryRepository
        var center: SecretaryActionCenter
        var transport: InMemorySecretaryTransport
    }

    private func makeEnv() -> Env {
        var doc = StudyDocument.blank(title: "物理", now: now.addingTimeInterval(-3600), id: "n1")
        doc.pages = [StudyPage.blank(id: "p0"), StudyPage.blank(id: "p1")]
        let repo = InMemorySecretaryRepository([doc])
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        var registry = SecretaryActionRegistry.standard()
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")
        registry.add(SecretaryFigureActions.definitions,
                     SecretaryFigureActions.handlers(SecretaryFigureEnvironment(measure: { Self.size($0) }, png: { _ in png })))
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry, clock: { [unowned self] in self.now })
        center.claimSettle = 0
        center.resources = SecretaryResources(imageDirectory: imageDir)
        return Env(repo: repo, center: center, transport: transport)
    }

    private func run(_ env: Env, _ args: SecretaryObject, id: String) async -> SecretaryObject? {
        env.transport.put("secretary:appcmd:\(id)", .object([
            "action": "figure_add", "args": .object(args), "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(-5))),
        ]))
        await env.center.scanPending()
        if env.center.pending.contains(where: { $0.id == id }) { _ = await env.center.confirm(id) }
        return env.transport.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    // MARK: 式

    func testFormulaUsesNamedValuesAndTheAxisVariable() throws {
        var names = try FigureNames(["v₀": 20, "g": 9.8])
        names.variable = "t"
        XCTAssertEqual(try names.formula("v0 - g t").evaluate(2), 0.4, accuracy: 1e-9)
        XCTAssertEqual(try names.formula("v = v₀ − gt").evaluate(2), 0.4, accuracy: 1e-9)
        XCTAssertEqual(try names.formula("v₀t − ½gt²").evaluate(2), 40 - 19.6, accuracy: 1e-9)
        XCTAssertEqual(try names.formula("x^2 + sin(t)").evaluate(0), 0, accuracy: 1e-9)
        XCTAssertEqual(try names.formula("e^(-t)").evaluate(1), exp(-1), accuracy: 1e-9)
        XCTAssertEqual(try names.formula("sqrt(t) + 2π").evaluate(4), 2 + 2 * Double.pi, accuracy: 1e-9)
        XCTAssertEqual(try names.value("v0^2/(2g)"), 400 / 19.6, accuracy: 1e-9)
    }

    func testFormulaDoesNotGuess() throws {
        let names = try FigureNames(["g": 1])
        XCTAssertThrowsError(try names.formula("a x + 1")) { XCTAssertTrue(($0 as? FigureError)?.message.contains("「a」の値") == true, "\($0)") }
        XCTAssertThrowsError(try names.formula("sin 2x")) { XCTAssertTrue(($0 as? FigureError)?.message.contains("括弧") == true, "\($0)") }
        XCTAssertThrowsError(try names.formula("x = 3"))
        XCTAssertThrowsError(try names.value("x"))
        XCTAssertThrowsError(try names.value("1/0"))
        XCTAssertThrowsError(try FigureNames(["sin": 1]))
    }

    func testTextReadsSubscripts() {
        XCTAssertEqual(FigureText("F_{AB}=x^2", size: 20).runs,
                       [.init(text: "F"), .init(text: "AB", level: -1), .init(text: "=x"), .init(text: "2", level: 1)])
        XCTAssertEqual(FigureText("v₀", size: 20).runs, [.init(text: "v₀")])
        XCTAssertEqual(FigureText("_", size: 20).runs, [.init(text: "_")])
    }

    // MARK: 置き方

    func testLineRunsBetweenItsEndsAndFillsToTheAxis() throws {
        let d = try drawing(#"{"axes":["t","v"],"vars":{"v0":2},"x":[0,5],"y":[-3,3],"draw":[{"f":"v0-t","on":[0,2],"fill":"blue"},{"f":"v0-t","on":[0,4],"c":"red"}]}"#)
        let line = try XCTUnwrap(d.strokes.first { $0.color == .rgb(0xD93025) })
        func x(_ v: Double) -> Double { Double(d.plot.minX) + v / 5 * Double(d.plot.width) }
        func y(_ v: Double) -> Double { Double(d.plot.maxY) - (v + 3) / 6 * Double(d.plot.height) }
        XCTAssertEqual(Double(try XCTUnwrap(line.points.first).x), x(0), accuracy: 0.01)
        XCTAssertEqual(Double(try XCTUnwrap(line.points.first).y), y(2), accuracy: 0.01)
        XCTAssertEqual(Double(try XCTUnwrap(line.points.last).x), x(4), accuracy: 0.01)
        XCTAssertEqual(Double(try XCTUnwrap(line.points.last).y), y(-2), accuracy: 0.01)
        let fill = try XCTUnwrap(d.strokes.first { $0.fill == .rgb(0x1E63D6) })
        XCTAssertNil(fill.color, "塗るだけの形に線は付かない")
        XCTAssertEqual(try XCTUnwrap(fill.points.map { Double($0.y) }.max()), y(0), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(fill.points.map { Double($0.x) }.max()), x(2), accuracy: 0.01)
    }

    func testFillBetweenTwoFormulas() throws {
        let d = try drawing(#"{"x":[0,2],"y":[0,4],"draw":[{"f":"x+2","to":"x","fill":"red"}]}"#)
        let fill = try XCTUnwrap(d.strokes.first { $0.fill != nil })
        XCTAssertEqual(Double(try XCTUnwrap(fill.points.last).y), Double(d.plot.maxY), accuracy: 0.01)
        XCTAssertEqual(Double(try XCTUnwrap(fill.points.first).y), Double(d.plot.midY), accuracy: 0.01)
    }

    func testNothingSticksOutOfThePicture() throws {
        let list = try XCTUnwrap(try json(Self.throwFigures).array)
        for (i, raw) in list.enumerated() {
            let d = try FigureLayout.drawing(try SecretaryFigureActions.figure(try XCTUnwrap(raw.object)), width: 330, height: nil, measure: Self.size)
            let box = CGRect(origin: .zero, size: d.size)
            for l in d.labels { XCTAssertTrue(box.contains(l.frame), "図\(i + 1) \(l.text.runs)") }
            for s in d.strokes where !s.clipped { for p in s.points { XCTAssertTrue(box.insetBy(dx: -0.01, dy: -0.01).contains(p), "図\(i + 1)") } }
            XCTAssertEqual(Double(d.size.width), 330)
        }
    }

    func testRangeFollowsTheContentWhenLeftOut() throws {
        let parabola = try figure(#"{"draw":[{"f":"x^2-4","on":[-3,3]},{"dot":[2,0]}]}"#).resolvedRange()
        XCTAssertLessThanOrEqual(parabola.xMin, -3)
        XCTAssertGreaterThanOrEqual(parabola.xMax, 3)
        XCTAssertLessThanOrEqual(parabola.yMin, -4)
        XCTAssertGreaterThan(parabola.yMax, 3)
        let motion = try figure(#"{"axes":["t","v"],"draw":[{"line":[[0,0],[2,10]]}]}"#).resolvedRange()
        XCTAssertEqual(motion.xMin, 0, "0 から始まる図の左端は軸に付く")
        XCTAssertEqual(motion.yMin, 0)
        XCTAssertGreaterThan(motion.yMax, 10)
    }

    func testCircleStaysRound() throws {
        let d = try drawing(#"{"axes":false,"draw":[{"circle":[0,0,1]},{"arrow":[[0,0],[2,1]],"c":"red"}]}"#)
        let circle = try XCTUnwrap(d.strokes.first { $0.closed && $0.color == .ink })
        let xs = circle.points.map { Double($0.x) }, ys = circle.points.map { Double($0.y) }
        XCTAssertEqual(try XCTUnwrap(xs.max()) - xs.min()!, try XCTUnwrap(ys.max()) - ys.min()!, accuracy: 0.5)
    }

    func testAutoTicksAndGiveHeight() throws {
        let d = try drawing(#"{"x":[-4,4],"y":[-2,2],"xt":true,"yt":true,"grid":true,"draw":[{"f":"sin(x)"}]}"#, height: 300)
        XCTAssertEqual(Double(d.size.height), 300, accuracy: 0.01)
        let words = d.labels.map { $0.text.runs.map(\.text).joined() }
        XCTAssertTrue(words.contains("−4") && words.contains("O") && !words.contains("0"), "\(words)")
    }

    func testMistakesAreExplained() {
        XCTAssertTrue(message(#"{"draw":[]}"#).contains("draw"))
        XCTAssertTrue(message(#"{"draw":[{"f":"x"},{"f":"x","line":[[0,0],[1,1]]}]}"#).contains("2 番目"))
        XCTAssertTrue(message(#"{"draw":[{"f":"x","colour":"red"}]}"#).contains("「colour」"))
        XCTAssertTrue(message(#"{"draw":[{"f":"x","c":"pinkish"}]}"#).contains("色"))
        XCTAssertTrue(message(#"{"x":[3,1],"draw":[{"f":"x"}]}"#).contains("x は"))
        XCTAssertTrue(message(#"{"x":[0,1],"y":[0,1],"draw":[{"text":"遠い","at":[50,50]}]}"#).contains("図"))
        XCTAssertTrue(message(#"{"draw":[{"arrow":[[0,0]]}]}"#).contains("2点"))
    }

    // MARK: 命令

    func testThreeFiguresGoOntoThePageInOneSave() async throws {
        let env = makeEnv()
        let args: SecretaryObject = ["note": "n1", "page": 2, "figures": try json(Self.throwFigures)]
        XCTAssertLessThan(String(decoding: try JSONEncoder().encode(SecretaryJSON.object(args)), as: UTF8.self).count, 4000,
                          "3枚が1回の呼び出し（4000字）に入る")
        let before = env.repo.saveCount
        let out = await run(env, args, id: "fig")
        XCTAssertEqual(out?["state"], "done", "\(String(describing: out))")
        XCTAssertEqual(env.repo.saveCount, before + 1)
        let page = try XCTUnwrap(env.repo.note(id: "n1")?.pages[1])
        XCTAssertEqual(page.imageNotes.map(\.id), ["fig-1", "fig-2", "fig-3"])
        XCTAssertEqual(Set(page.imageNotes.map(\.imageKey)).count, 3)
        XCTAssertEqual(Double(page.imageNotes[0].rect.minX), Double(page.imageWidth) * 0.09, accuracy: 0.01)
        XCTAssertEqual(Double(page.imageNotes[0].rect.width), Double(page.imageWidth) * 0.5, accuracy: 0.01)
        for image in page.imageNotes {
            XCTAssertTrue(FileManager.default.fileExists(atPath: imageDir.appendingPathComponent(image.imageKey).path))
        }
        _ = await env.center.undo("fig")
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[1].imageNotes.count, 0)
    }

    func testRedrawKeepsThePlaceAndUndoBringsBackTheOldOne() async throws {
        let env = makeEnv()
        _ = await run(env, ["note": "n1", "figures": [["at": [0.2, 0.3, 0.4], "draw": [["f": "x^2"]]]]], id: "one")
        // 本人が動かした後でも、その場所で描き直す。
        var moved = try XCTUnwrap(env.repo.note(id: "n1"))
        moved.pages[0].imageNotes[0].rect.origin.x += 77
        try env.repo.save(moved)
        let old = moved.pages[0].imageNotes[0]
        let out = await run(env, ["note": "n1", "figures": [["id": "one-1", "draw": [["f": "x^3"]]]]], id: "two")
        XCTAssertEqual(out?["state"], "done", "\(String(describing: out))")
        let new = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0].imageNotes.first)
        XCTAssertEqual(env.repo.note(id: "n1")?.pages[0].imageNotes.count, 1)
        XCTAssertEqual(new.id, "one-1")
        XCTAssertNotEqual(new.imageKey, old.imageKey)
        XCTAssertEqual(new.rect.origin, old.rect.origin)
        XCTAssertEqual(Double(new.rect.width), Double(old.rect.width), accuracy: 0.01)
        _ = await env.center.undo("two")
        let back = try XCTUnwrap(env.repo.note(id: "n1")?.pages[0].imageNotes.first)
        XCTAssertEqual(back.imageKey, old.imageKey)
        XCTAssertEqual(Double(back.rect.minX), Double(old.rect.minX), accuracy: 0.01)
        XCTAssertEqual(Double(back.rect.height), Double(old.rect.height), accuracy: 0.01)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageDir.appendingPathComponent(old.imageKey).path))
    }

    func testAMistakeInOneFigureChangesNothing() async throws {
        let env = makeEnv()
        let before = env.repo.saveCount
        let out = await run(env, ["note": "n1", "figures": [["draw": [["f": "x"]]], ["draw": [["f": "q x"]]]]], id: "bad")
        XCTAssertNotEqual(out?["state"], "done")
        XCTAssertTrue("\(String(describing: out))".contains("図 2"), "\(String(describing: out))")
        XCTAssertEqual(env.repo.saveCount, before)
        let missing = await run(env, ["note": "n1", "figures": [["id": "nope", "draw": [["f": "x"]]]]], id: "missing")
        XCTAssertNotEqual(missing?["state"], "done")
    }

    func testListedWithItsArguments() throws {
        let registry = SecretaryActionRegistry.standard()
        let definition = try XCTUnwrap(registry.definition("figure_add"))
        XCTAssertNotNil(registry.handlers["figure_add"])
        XCTAssertFalse(definition.readOnly)
        XCTAssertFalse(definition.needsDevice)
    }
}
