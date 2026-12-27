import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PrintNoteNotes

/// ノートの上の解説（台本の読み取り・場所合わせ・再生の順番・残す形・命令の口）。画面・声は使わない。
@MainActor
final class ExplainTests: XCTestCase {
    /// にせの声。進み具合と話し終わりを、テストから知らせる。
    private final class FakeVoice: ExplainVoice {
        var works = true
        var spoken: [String] = []
        var log: [String] = []
        var progress: (@MainActor (Int) -> Void)?
        var finish: (@MainActor () -> Void)?
        func speak(_ text: String, onProgress: @escaping @MainActor (Int) -> Void, onFinish: @escaping @MainActor () -> Void) -> Bool {
            guard works else { return false }
            spoken.append(text)
            progress = onProgress
            finish = onFinish
            return true
        }
        func pause() { log.append("pause") }
        func resume() { log.append("resume") }
        func stop() { log.append("stop") }
    }

    private final class FakeStage: ExplainStage {
        let player: ExplainPlayer
        var ready = true
        var closed = 0
        var aloud: Bool?
        var speed: Double?
        init(voice: ExplainVoice) { player = ExplainPlayer(voice: voice) }
        func prepare(noteID: String) -> Bool { ready }
        var voice: String?
        var voiceNote = "自然な声"
        func configure(aloud: Bool?, speed: Double?, voice: String?) {
            self.voice = voice
            self.aloud = aloud
            self.speed = speed
            if let aloud { player.setSpeaksAloud(aloud) }
        }
        var settled = 0
        var canUndo = true
        func settle() { settled += 1 }
        func undoWriting() -> Bool {
            if canUndo { player.clearMarks(); player.forgetWritten() }
            return canUndo
        }
        func close() {
            closed += 1
            player.clearMarks()
            player.stop()
        }
    }

    private func page(_ id: String = "p1") -> StudyPage {
        var page = StudyPage.blank(id: id)
        page.imageWidth = 1000
        page.imageHeight = 1400
        return page
    }

    private func json(_ text: String) throws -> SecretaryJSON {
        try XCTUnwrap(SecretaryJSON.parse(Data(text.utf8)))
    }

    /// にせの字（縦の1本と横の1本）。「☃」だけは線にできない字とする。
    private static func glyph(_ character: Character) -> ExplainGlyph? {
        guard character != "☃" else { return nil }
        return ExplainGlyph(strokes: [[CGPoint(x: 0.5, y: -0.8), CGPoint(x: 0.5, y: 0)], [CGPoint(x: 0.1, y: -0.4), CGPoint(x: 0.9, y: -0.4)]], advance: 1)
    }

    private func ready(_ text: String, matches: [String: [CGRect]] = [:], page: StudyPage? = nil) throws -> [ExplainReadyStep] {
        try ready(text, places: matches.mapValues { $0.map { ExplainPlace($0) } }, page: page)
    }

    private func ready(_ text: String, places: [String: [ExplainPlace]], page: StudyPage? = nil) throws -> [ExplainReadyStep] {
        try ExplainResolver.resolve(try ExplainScript.parse(try json(text)), page: page ?? self.page(), matches: places,
                                    glyph: { character, _ in Self.glyph(character) })
    }

    /// 動きの書く線（書かない動きなら空）。
    private func ink(_ move: ExplainMove) -> [[CGPoint]] {
        guard case .draw(let shape, _) = move.kind else { return [] }
        return shape.lines
    }

    private func bounds(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    /// 点が、閉じた線の中にあるか。
    private func inside(_ p: CGPoint, _ line: [CGPoint]) -> Bool {
        var odd = false
        for (a, b) in zip(line, line.dropFirst() + [line[0]]) where (a.y > p.y) != (b.y > p.y) {
            if p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { odd.toggle() }
        }
        return odd
    }

    private func run(_ player: ExplainPlayer, _ seconds: Double, step: Double = 1.0 / 60) {
        for _ in 0..<Int((seconds / step).rounded()) { player.advance(step) }
    }

    private func message(_ body: () throws -> Void) -> String {
        do { try body() } catch let e as SecretaryActionError { return e.message } catch { return "\(error)" }
        return ""
    }

    // MARK: 台本

    func testParseTellsWhichStepIsWrong() async throws {
        XCTAssertEqual(message { _ = try ExplainScript.parse(try json("[]")) }, "steps が空です")
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"say":"a"},{"do":[{"type":"move"}]}]"#)) }.hasPrefix("手順2の動き1: 場所"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"do":[{"type":"fly"}]}]"#)) }.hasPrefix("手順1の動き1: type は"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"do":[{"type":"circle","box":[0.1,0.2,300,40]}]}]"#)) }.contains("0〜1"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"do":[{"type":"line","points":[[0,0]]}]}]"#)) }.contains("2〜60 点"))
        XCTAssertTrue(message { _ = try ExplainScript.parse(try json(#"[{"pause":1}]"#)) }.contains("say も do もありません"))
    }

    // MARK: 場所

    func testFindSnapsToTheWordNearTheBox() async throws {
        let words = ["who": [CGRect(x: 100, y: 100, width: 40, height: 20), CGRect(x: 600, y: 900, width: 40, height: 20)]]
        // box に近い方の who を選ぶ（目で測った box は少しずれている）。
        let near = try ready(#"[{"do":[{"type":"box","find":"who","box":[0.58,0.66,0.05,0.02]}]}]"#, matches: words)
        let points = ink(near[0].moves[0])[0]
        XCTAssertEqual(points[0].x, 592.8, accuracy: 0.01)
        XCTAssertEqual(points[0].y, 892.8, accuracy: 0.01)
        // どの who からも遠ければ、box をそのまま使う。
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1400)
        let places = words.mapValues { $0.map { ExplainPlace($0) } }
        func at(_ target: ExplainTarget) -> Double? { ExplainResolver.locate(target, area: area, matches: places).map { Double($0.bounds.minX) } }
        XCTAssertEqual(at(ExplainTarget(find: "who", box: CGRect(x: 0.3, y: 0.4, width: 0.05, height: 0.02))) ?? 0, 300, accuracy: 0.01)
        // nth は順番。box が無ければ最初。
        XCTAssertEqual(at(ExplainTarget(find: "who", nth: 2)), 600)
        XCTAssertNil(at(ExplainTarget(find: "who", nth: 3)))
        XCTAssertEqual(at(ExplainTarget(find: "who")), 100)
    }

    /// 実機で線がずれたページと同じ大きさ（箱の高さは字の約4倍）。
    private func textBoxLines(_ text: String, width: Double = 1233.7) -> [TextLine] {
        let size = 53.01, step = 28.0
        var out: [TextLine] = []
        var row = "", x = 0.0
        func flush() {
            guard !row.isEmpty else { return }
            let top = 171.8 + Double(out.count) * size * 1.25 + size * 0.14
            let chars = row.indices.enumerated().map { i, _ in CGRect(x: 121.6 + Double(i) * step, y: top, width: step, height: size * 1.04) }
            out.append(TextLine(text: row, bounds: chars.reduce(CGRect.null) { $0.union($1) }, chars: chars))
            row = ""
            x = 0
        }
        for word in text.split(separator: " ") {
            let w = Double(word.count + 1) * step
            if x + w > width { flush() }
            row += word + " "
            x += w
        }
        flush()
        return out
    }

    func testAWordInATextBoxIsMarkedAtTheWordNotTheBox() async throws {
        var p = page()
        p.imageWidth = 1420
        p.imageHeight = 2048
        let box = CGRect(x: 113.6, y: 163.84, width: 1249.6, height: 196.15)
        let found = ExplainWords.find("celebrate", in: textBoxLines("Every morning the birds celebrate"))
        XCTAssertEqual(found.count, 1)
        let word = try XCTUnwrap(found.first).bounds
        XCTAssertEqual(word.width, 9 * 28, accuracy: 0.01)
        // 目で測った box（箱全体）を一緒に書いても、語に合う。
        let steps = try ready(#"[{"do":[{"type":"underline","find":"celebrate","box":[0.5,0.08,0.2,0.05]},{"type":"circle","find":"celebrate"}]}]"#,
                              places: ["celebrate": found], page: p)
        let line = bounds(ink(steps[0].moves[0])[0])
        XCTAssertEqual(line.minX, word.minX, accuracy: 0.01)
        XCTAssertEqual(line.maxX, word.maxX, accuracy: 0.01)
        XCTAssertLessThan(line.maxY - word.maxY, 53.01 * 0.2, "字のすぐ下")
        XCTAssertGreaterThan(line.minY, word.maxY)
        XCTAssertLessThan(line.maxY, box.maxY - 80, "箱の下の端ではない")
        let circle = bounds(ink(steps[0].moves[1])[0])
        XCTAssertLessThan(circle.height, word.height * 1.8)
        XCTAssertLessThan(circle.width, word.width * 1.35)
    }

    func testAPhraseThatWrapsIsMarkedLineByLine() async throws {
        let lines = textBoxLines("the small garden of my grandmother", width: 700)
        XCTAssertEqual(lines.count, 2)
        let found = ExplainWords.find("garden of my Ｇrandmother", in: lines)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].lines.count, 2)
        let steps = try ready(#"[{"say":"この garden です","do":[{"type":"underline","find":"x","on":"garden"},{"type":"circle","find":"x"},{"type":"write","text":"語","find":"x"}]}]"#,
                              places: ["x": found])
        let moves = steps[0].moves
        XCTAssertEqual(moves.count, 5, "下線2本・丸2つ・文字1つ")
        XCTAssertEqual(moves[0].startsAt, 3)
        XCTAssertNil(moves[1].startsAt)
        for (move, line) in zip(moves, found[0].lines) {
            XCTAssertEqual(bounds(ink(move)[0]).minX, line.minX, accuracy: 0.01)
            XCTAssertEqual(bounds(ink(move)[0]).minY, line.maxY, accuracy: 6)
        }
        XCTAssertGreaterThan(moves[4].focus?.minY ?? 0, found[0].bounds.maxY)
        // 同じ語が2回・行の頭と終わり・無い語。
        XCTAssertEqual(ExplainWords.find("gr", in: lines).count, 1)
        XCTAssertEqual(ExplainWords.find("m", in: lines).count, 3)
        XCTAssertEqual(ExplainWords.find("code", in: lines).count, 0)
        XCTAssertEqual(ExplainWords.find(" ", in: lines).count, 0)
    }

    func testARotatedBoxIsMeasuredWhereItIsDrawn() async throws {
        let r = CGRect(x: 10, y: 0, width: 20, height: 10)
        XCTAssertEqual(ExplainWords.rotated(r, by: 0, around: .zero), r)
        let turned = ExplainWords.rotated(r, by: 90, around: .zero)
        XCTAssertEqual(turned.minX, -10, accuracy: 0.001)
        XCTAssertEqual(turned.minY, 10, accuracy: 0.001)
        XCTAssertEqual(turned.height, 20, accuracy: 0.001)
    }

    func testACircleGoesAroundTheLettersAndStaysClose() async throws {
        // 1字・短い語・長い語句・低い枠・大きい枠。
        for r in [CGRect(x: 100, y: 100, width: 24, height: 40), CGRect(x: 300, y: 80, width: 150, height: 45), CGRect(x: 60, y: 500, width: 1100, height: 42),
                  CGRect(x: 200, y: 700, width: 400, height: 8), CGRect(x: 200, y: 900, width: 500, height: 400)] {
            let line = ExplainGeometry.circle(around: r, unit: 1420 * 0.045)
            for p in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)] {
                XCTAssertTrue(inside(p, line), "角の字に線がかかる \(r)")
            }
            let b = bounds(line)
            let unit = min(Double(r.height), 1420 * 0.045)
            XCTAssertLessThan(Double(b.height - r.height) / 2, max(unit * 0.6, Double(r.height) * 0.12, 6), "上下の字まで届かない \(r)")
            XCTAssertLessThan(Double(b.width - r.width) / 2, max(unit * 0.5, Double(r.width) * 0.12, 8), "\(r)")
            // 書き終わりは書き始めを通り過ぎ、ぴったりは重ならない。急な角も無い。
            XCTAssertGreaterThan(hypot(line[0].x - line[line.count - 1].x, line[0].y - line[line.count - 1].y), unit * 0.05)
            XCTAssertEqual(ExplainGeometry.circle(around: r, unit: 1420 * 0.045), line, "同じ所はいつも同じ形")
        }
        // 長い語句は平たい輪（だ円だと端の字にかかる）。
        let long = CGRect(x: 60, y: 500, width: 1100, height: 42)
        XCTAssertLessThan(bounds(ExplainGeometry.circle(around: long, unit: 64)).height, 42 * 2)
    }

    func testAWordThatIsNowhereIsRefused() async throws {
        let text = message { _ = try ready(#"[{"say":"ここ","do":[{"type":"circle","find":"whom"}]}]"#) }
        XCTAssertTrue(text.contains("「whom」"), text)
        // box もあれば、そこを指す。
        XCTAssertEqual(try ready(#"[{"do":[{"type":"circle","find":"whom","box":[0.1,0.1,0.1,0.1]}]}]"#)[0].moves.count, 1)
    }

    func testWrittenTextStaysOnThePage() async throws {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1400)
        for at in ["[0.98,0.99]", "[0,0]", "[1,1]"] {
            let steps = try ready(#"[{"do":[{"type":"write","text":"関係代名詞の主格なので後ろに動詞が来る","at":"# + at + "}]}]")
            let lines = ink(steps[0].moves[0])
            XCTAssertEqual(lines.count, 19 * 2)
            for p in lines.joined() { XCTAssertTrue(area.contains(p), "\(p)") }
        }
        // 語を指したら、そのすぐ下に書く。いちばん下の語なら上。
        let low = ["終わり": [CGRect(x: 100, y: 1370, width: 80, height: 25)]]
        let steps = try ready(#"[{"do":[{"type":"write","text":"注意","find":"終わり"}]}]"#, matches: low)
        XCTAssertLessThan(steps[0].moves[0].focus?.maxY ?? 9999, 1370)
    }

    func testTheCoordinatesAreThoseOfThePageImageOnAWidenedPage() async throws {
        var wide = page()
        let steps0 = try ready(#"[{"do":[{"type":"move","at":[0.5,0.5]}]}]"#, page: wide)
        XCTAssertEqual(steps0[0].moves[0].kind, .move(CGPoint(x: 500, y: 700)))
        // ページの外に広げて書いたページ: page_image の絵（使った所まで）に対する割合。
        var board = PageFreeboard()
        board.left = 500
        board.write(into: &wide.extra)
        wide.strokes = [Stroke(id: "s", color: 0, width: 2, isMarker: false, points: [CGPoint(x: -300, y: 100), CGPoint(x: -200, y: 200)])]
        let area = PageExportArea.rect(for: wide)
        XCTAssertLessThan(area.minX, 0)
        let steps = try ready(#"[{"do":[{"type":"move","at":[0,0.5]}]}]"#, page: wide)
        XCTAssertEqual(steps[0].moves[0].kind, .move(CGPoint(x: area.minX, y: area.midY)))
    }

    // MARK: 再生

    func testAMoveWaitsForItsWord() async throws {
        let voice = FakeVoice()
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"主語は彼、動詞はisです","do":[{"type":"move","at":[0.1,0.1]},{"type":"underline","box":[0.5,0.5,0.1,0.02],"on":"is"}],"pause":0}]"#))
        XCTAssertEqual(player.state, .playing)
        run(player, 3)
        XCTAssertEqual(voice.spoken, ["主語は彼、動詞はisです"])
        XCTAssertEqual(player.cursor, CGPoint(x: 100, y: 140))
        XCTAssertTrue(player.marks.isEmpty, "声が is まで来るまで引かない")
        voice.progress?(8)
        run(player, 0.4)
        XCTAssertTrue(player.marks.isEmpty, "カーソルが書き始めの所へ行く")
        run(player, 0.5)
        XCTAssertEqual(player.marks.count, 1)
        XCTAssertLessThan(player.marks[0].progress, 1)
        run(player, 1.5)
        XCTAssertEqual(player.marks[0].progress, 1)
        XCTAssertEqual(player.state, .playing, "話し終わるまで次へ行かない")
        voice.finish?()
        run(player, 0.1)
        XCTAssertEqual(player.state, .finished)
        XCTAssertNil(player.cursor)
        XCTAssertEqual(player.marks.count, 1, "書き込みは残る")
    }

    func testCaptionsKeepTimeWithoutAVoice() async throws {
        let voice = FakeVoice()
        voice.works = false
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"これは七文字だ","pause":0},{"say":"次","pause":0}]"#))
        run(player, 0.8)
        XCTAssertEqual(player.index, 0)
        run(player, 0.4)
        XCTAssertEqual(player.index, 1)
        run(player, 1)
        XCTAssertEqual(player.state, .finished)
    }

    func testASilentVoiceDoesNotHangTheLesson() async throws {
        let player = ExplainPlayer(voice: FakeVoice())
        player.append(try ready(#"[{"say":"短い文","pause":0}]"#))
        run(player, 4)
        XCTAssertEqual(player.state, .playing)
        run(player, 2)
        XCTAssertEqual(player.state, .finished)
    }

    func testPauseAppendResumeAndBack() async throws {
        let voice = FakeVoice()
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"一","do":[{"type":"circle","box":[0.1,0.1,0.1,0.1]}],"pause":0},{"say":"二","do":[{"type":"circle","box":[0.5,0.5,0.1,0.1]}],"pause":0}]"#))
        run(player, 2)
        voice.finish?()
        run(player, 0.1)
        XCTAssertEqual(player.index, 1)
        run(player, 2)
        XCTAssertEqual(player.marks.count, 2)
        player.pause()
        XCTAssertEqual(voice.log.last, "pause")
        let before = player.marks
        run(player, 5)
        XCTAssertEqual(player.marks, before, "止めている間は動かない")
        player.append(try ready(#"[{"say":"三"}]"#))
        XCTAssertEqual(player.state, .paused, "止めている間に足しても、勝手に始めない")
        XCTAssertEqual(player.steps.count, 3)
        player.resume()
        XCTAssertEqual(voice.log.last, "resume")
        // もう一度: 今の手順の書き込みだけ消して、頭から。
        let old = voice.finish
        player.back()
        XCTAssertEqual(player.index, 1)
        XCTAssertEqual(player.marks.map(\.step), [0])
        run(player, 0.05)
        XCTAssertEqual(voice.spoken, ["一", "二", "二"])
        old?()
        run(player, 3)
        XCTAssertEqual(player.index, 1, "止めた声の遅れた知らせで先へ進まない")
        // 始めてすぐなら、1つ前から。
        player.back()
        run(player, 0.5)
        player.back()
        XCTAssertEqual(player.index, 0)
        XCTAssertTrue(player.marks.isEmpty)
    }

    func testMutingInTheMiddleGoesOnWithCaptions() async throws {
        let voice = FakeVoice()
        let player = ExplainPlayer(voice: voice)
        player.append(try ready(#"[{"say":"あいうえおかきくけこさしすせ","pause":0}]"#))
        run(player, 0.5)
        voice.progress?(7)
        player.setSpeaksAloud(false)
        XCTAssertEqual(voice.log.last, "stop")
        run(player, 0.8)
        XCTAssertEqual(player.state, .playing)
        run(player, 0.4)
        XCTAssertEqual(player.state, .finished)
    }

    func testReplaceAndStop() async throws {
        let voice = FakeVoice()
        voice.works = false
        let player = ExplainPlayer(voice: voice)
        XCTAssertTrue(message { _ = try ready(#"[{"do":[{"type":"clear"}]}]"#) }.contains("undo"))
        // 書いている途中で消しても、落ちずに進む。
        player.append(try ready(#"[{"do":[{"type":"box","box":[0.1,0.1,0.5,0.5]}],"pause":0}]"#))
        run(player, 0.3)
        XCTAssertEqual(player.marks.count, 1)
        player.clearMarks()
        run(player, 3)
        XCTAssertEqual(player.state, .finished)
        player.replace(with: try ready(#"[{"say":"新しい"}]"#))
        XCTAssertEqual(player.steps.count, 1)
        XCTAssertEqual(player.state, .playing)
        player.stop()
        XCTAssertEqual(player.state, .idle)
        XCTAssertEqual(player.remainingSeconds, 0)
    }

    func testALongConversationDoesNotGrowForever() async throws {
        let voice = FakeVoice()
        voice.works = false
        let player = ExplainPlayer(voice: voice)
        let five = try ready(#"[{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0},{"do":[{"type":"wait","seconds":0}],"pause":0}]"#)
        for _ in 0..<60 {
            player.append(five)
            run(player, 0.5)
            XCTAssertEqual(player.state, .finished)
        }
        XCTAssertLessThanOrEqual(player.steps.count, ExplainPlayer.maxKept)
        XCTAssertEqual(player.index, player.steps.count)
    }

    // MARK: 読み上げの言葉

    func testEnglishInsideJapaneseIsReadInEnglish() async throws {
        let text = "ここの who is は、x の値です。"
        let runs = ExplainSpeech.runs(text)
        XCTAssertEqual(runs.map(\.text), ["ここの ", "who is ", "は、x の値です。"])
        XCTAssertEqual(runs.map(\.english), [false, true, false])
        XCTAssertEqual(runs.map(\.text).joined(), text)
        for run in runs {
            let from = text.utf16.index(text.startIndex, offsetBy: run.offset)
            XCTAssertTrue(text[from...].hasPrefix(run.text))
        }
        XCTAssertEqual(ExplainSpeech.runs("I am a boy.").map(\.english), [true])
        XCTAssertEqual(ExplainSpeech.runs("").count, 0)
    }

    func testWordOnAPhotoPageDoesNotReachThePageCorner() async throws {
        // 写真のページ: 読み取りが、空白の枠だけをページの左上の隅（大きさ0）で返した行。
        let text = "It is a little change that"
        var x = 200.0
        let chars = text.map { ch -> CGRect in
            defer { x += 10 }
            return ch == " " ? .zero : CGRect(x: x, y: 780, width: 10, height: 28)
        }
        let line = TextLine(text: text, bounds: CGRect(x: 200, y: 780, width: 260, height: 28), chars: chars)
        let layout = PageTextLayout([line])
        let word = CGRect(x: 260, y: 780, width: 150, height: 28)
        XCTAssertEqual(layout.findAll("a little change"), [word])
        XCTAssertEqual(ExplainWords.find("a little change", in: [line]).map(\.bounds), [word])
        XCTAssertEqual(line.chars[0], chars[0], "ちゃんとした枠は変えない")

        // それでも隅まで広がった枠が来たら、box をそのまま使う（丸・下線・蛍光ペンのどれも）。
        let bad = ["a little change": [CGRect(x: 0, y: 0, width: 420, height: 810)]]
        for type in ["circle", "box", "underline", "highlight"] {
            let both = try ready(#"[{"do":[{"type":"\#(type)","find":"a little change","box":[0.268,0.558,0.152,0.021]}]}]"#, matches: bad)
            let only = try ready(#"[{"do":[{"type":"\#(type)","box":[0.268,0.558,0.152,0.021]}]}]"#)
            XCTAssertEqual(both, only, type)
        }
        // 正しい枠が近くにもあれば、そちらに合わせる。
        let mixed = ["a little change": bad["a little change"]! + [word]]
        let steps = try ready(#"[{"do":[{"type":"highlight","find":"a little change","box":[0.268,0.558,0.152,0.021]}]}]"#, matches: mixed)
        XCTAssertEqual(steps[0].moves[0].focus, word)
    }

    // MARK: 色と太さ

    func testBlackHighlighterIsNotGray() async throws {
        func color(_ name: String) throws -> Int? {
            let move = try ready(#"[{"do":[{"type":"highlight","box":[0.1,0.1,0.2,0.03],"color":"\#(name)"}]}]"#)[0].moves[0]
            guard case .draw(.band, let argb) = move.kind else { return nil }
            return argb
        }
        XCTAssertEqual(try color("black"), ExplainColor.orange.argb)
        XCTAssertEqual(try color("red"), ExplainColor.red.argb)
    }

    func testColorAndWidthReachTheNoteForEveryKindOfMark() async throws {
        var p = page()
        p.imageWidth = 1420
        p.imageHeight = 2048
        func strokes(_ extra: String) throws -> [Stroke] {
            let place = #""box":[0.1,0.1,0.2,0.03]"#, points = #""points":[[0.1,0.5],[0.4,0.5]]"#
            let actions = ["circle", "box", "underline"].map { #"{"type":"\#($0)",\#(place)\#(extra)}"# }
                + ["line", "arrow"].map { #"{"type":"\#($0)",\#(points)\#(extra)}"# }
                + [#"{"type":"write","text":"主",\#(place)\#(extra)}"#]
            let moves = try ready(#"[{"do":[\#(actions.joined(separator: ","))]}]"#, page: p)[0].moves
            XCTAssertEqual(moves.count, 6)
            return moves.flatMap { move -> [Stroke] in
                guard case .draw(let shape, let argb) = move.kind else { return [] }
                return ExplainKeep.strokes(ExplainMark(id: 0, pageID: "p", shape: shape, argb: argb, step: 0))
            }
        }
        let plain = try strokes("")
        let thin = try strokes(#","color":"black","width":"thin""#)
        let thick = try strokes(#","color":"black","width":"thick""#)
        XCTAssertEqual(plain.count, 7, "字は2画")
        // 指定が無ければ、今までの紫と太さ。
        XCTAssertTrue(plain.allSatisfy { $0.color == 0xFF89_44D6 })
        for stroke in plain.prefix(5) { XCTAssertEqual(stroke.width, 1420 * 0.0024, accuracy: 0.0001) }
        XCTAssertEqual(plain[5].width, 1420 * 0.022 * 0.08, accuracy: 0.0001)
        XCTAssertEqual(thin.map(\.width), plain.map(\.width), "細いは今までと同じ")
        XCTAssertEqual(thin.map(\.points), plain.map(\.points))
        XCTAssertTrue((thin + thick).allSatisfy { $0.color == 0xFF00_0000 && !$0.isMarker })
        // 太いは、線は2倍より上、字も見て分かる差。
        for (a, b) in zip(thin.prefix(5), thick) { XCTAssertGreaterThan(b.width, a.width * 2) }
        for (a, b) in zip(thin.suffix(2), thick.suffix(2)) { XCTAssertGreaterThan(b.width, a.width * 1.2) }
        // 太い下線も、字にかからない。
        XCTAssertGreaterThan(bounds(thick[2].points).minY - thick[2].width / 2, 2048 * 0.13)
        for bad in [#""bold""#, "3"] {
            XCTAssertTrue(message { _ = try ready(#"[{"do":[{"type":"circle","box":[0.1,0.1,0.1,0.1],"width":\#(bad)}]}]"#) }.contains("thin / thick"))
        }
    }

    // MARK: ノートに入れる

    func testWritingBecomesOrdinaryPenStrokes() async throws {
        let player = ExplainPlayer(voice: FakeVoice())
        player.setSpeaksAloud(false)
        player.append(try ready(#"[{"do":[{"type":"circle","box":[0.1,0.1,0.1,0.05]},{"type":"highlight","box":[0.3,0.3,0.2,0.02]},{"type":"write","text":"主 格","at":[0.5,0.5]}],"pause":0}]"#))
        run(player, 8)
        XCTAssertEqual(player.state, .finished)
        let strokes = player.marks.map(ExplainKeep.strokes)
        XCTAssertEqual(strokes.map(\.count), [1, 1, 4], "文字も字の画ごとの線（空白は線にしない）")
        XCTAssertEqual(strokes.joined().filter(\.isMarker).count, 1)
        for stroke in strokes.joined() {
            XCTAssertTrue(stroke.extra.isEmpty, "本人の線に無い印は付けない")
            XCTAssertNil(stroke.shape)
            XCTAssertGreaterThan(stroke.points.count, 1)
        }
        XCTAssertLessThan(strokes[0][0].width, 3)
        // 線にできない字は、書けたふりをせずに断る。
        let text = message { _ = try ready(#"[{"do":[{"type":"write","text":"雪☃","at":[0.5,0.5]}]}]"#) }
        XCTAssertTrue(text.contains("「☃」"), text)
    }

    func testEachMarkGoesIntoTheNoteOnce() async throws {
        let player = ExplainPlayer(voice: FakeVoice())
        player.setSpeaksAloud(false)
        let writer = ExplainWriter()
        var note: [(String, Int)] = []
        var open = true
        var clock = 0.0
        func play(_ seconds: Double) {
            for _ in 0..<Int(seconds * 60) {
                player.advance(1.0 / 60)
                clock += 1.0 / 60
                writer.settle(player, now: clock) { page, strokes in
                    guard open else { return false }
                    note.append((page, strokes.count))
                    return true
                }
            }
        }
        player.append(try ready(#"[{"do":[{"type":"circle","box":[0.1,0.1,0.1,0.05]},{"type":"underline","box":[0.5,0.5,0.1,0.02]}],"pause":0}]"#))
        play(0.1)
        XCTAssertTrue(note.isEmpty, "書き終わるまで入れない")
        // 本人が書いている間は待ち、離したら入れる（重ねた絵は出たまま）。
        open = false
        play(4)
        XCTAssertEqual(player.state, .finished)
        XCTAssertEqual(player.marks.count, 2)
        XCTAssertEqual(player.markCount, 2)
        open = true
        play(0.05)
        XCTAssertEqual(note.map(\.1), [2])
        XCTAssertEqual(player.marks.count, 2, "ノートの線が出るまで、少し残す")
        play(0.4)
        XCTAssertTrue(player.marks.isEmpty)
        XCTAssertEqual(player.markCount, 2)
        // もう一度: 書いて見せるが、ノートには2本目を入れない。
        player.back()
        play(4)
        XCTAssertEqual(note.count, 1)
        XCTAssertTrue(player.marks.isEmpty)
        // 続きは足される。まとめて元に戻した後にもう一度見せたら、また入れる。
        player.append(try ready(#"[{"do":[{"type":"circle","box":[0.3,0.3,0.1,0.05]}],"pause":0}]"#))
        play(3)
        XCTAssertEqual(note.count, 2)
        XCTAssertEqual(player.markCount, 3)
        player.forgetWritten()
        player.back()
        play(3)
        XCTAssertEqual(note.count, 3)
        // 新しい解説の書き込みは、前の回と別に数える。
        let before = player.run
        player.replace(with: try ready(#"[{"do":[{"type":"circle","box":[0.1,0.1,0.1,0.05]}],"pause":0}]"#))
        XCTAssertGreaterThan(player.run, before)
        play(3)
        XCTAssertEqual(note.count, 4)
        XCTAssertEqual(player.markCount, 1)
    }

    // MARK: 字を線にする

    private func bitmap(_ rows: [String], times k: Int) -> ExplainBitmap {
        let on = rows.flatMap { row in Array(repeating: row.flatMap { Array(repeating: $0 == "#", count: k) }, count: k).flatMap { $0 } }
        return ExplainBitmap(width: rows[0].count * k, height: rows.count * k, on: on)
    }

    func testAFilledLetterBecomesPenLines() async throws {
        // 十: 縦と横の2本。
        let cross = ExplainLetters.centerlines(bitmap([".......", "...#...", "...#...", ".#####.", "...#...", "...#...", "......."], times: 8))
        XCTAssertEqual(cross.count, 2)
        for line in cross { XCTAssertGreaterThan(ExplainGeometry.length(line), 30) }
        // 口: ひと続きの輪。
        let ring = ExplainLetters.centerlines(bitmap([".......", ".#####.", ".#...#.", ".#...#.", ".#...#.", ".#####.", "......."], times: 8))
        XCTAssertEqual(ring.count, 1)
        XCTAssertEqual(ExplainGeometry.length(ring[0]), 128, accuracy: 24)
        // 点は短い線（遠くまで延びない）。何も無ければ線も無い。
        let dot = ExplainLetters.centerlines(bitmap([".....", ".....", "..#..", ".....", "....."], times: 8))
        XCTAssertEqual(dot.count, 1)
        XCTAssertLessThan(ExplainGeometry.length(dot[0]), 14)
        XCTAssertTrue(ExplainLetters.centerlines(bitmap(["..", ".."], times: 8)).isEmpty)
    }

    // MARK: 命令の口

    private var now = Date(timeIntervalSince1970: 1_797_044_400)

    private func center(_ stage: ExplainStage?, open: SecretaryOpenPage?, repo: InMemorySecretaryRepository,
                        find: @escaping @MainActor (StudyPage, [String]) async -> [String: [ExplainPlace]] = { _, _ in [:] })
        -> (SecretaryActionCenter, InMemorySecretaryTransport) {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        var registry = SecretaryActionRegistry.standard()
        registry.add(SecretaryExplainActions.definitions, SecretaryExplainActions.handlers(SecretaryExplainEnvironment(
            openPage: { open }, isLocked: { $0 == "locked" }, find: find, glyph: { character, _ in Self.glyph(character) },
            stage: { stage })))
        let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry, clock: { [unowned self] in self.now })
        center.claimSettle = 0
        return (center, transport)
    }

    private func send(_ id: String, _ action: String, _ args: String, _ c: (SecretaryActionCenter, InMemorySecretaryTransport),
                      age: TimeInterval = 0, newest: Bool = false) async throws -> SecretaryObject? {
        c.1.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": .string(action), "args": try json(args), "device": "ipad-1",
            "at": .string(SecretaryTime.jstISO(now.addingTimeInterval(-age)))]))
        if newest { await c.0.scanNewest() } else { await c.0.scanPending() }
        XCTAssertTrue(c.0.pending.isEmpty, "確認のカードは出さない")
        return c.1.value(SecretaryActionCenter.resPrefix + id)?.object
    }

    func testPlayStartsAtOnceWithoutACard() async throws {
        var doc = StudyDocument.blank(title: "英語", id: "n1")
        doc.pages = [page("p1"), page("p2")]
        let repo = InMemorySecretaryRepository([doc])
        let stage = FakeStage(voice: FakeVoice())
        var asked: [String] = []
        let c = center(stage, open: SecretaryOpenPage(document: doc, pageIndex: 1), repo: repo) { page, words in
            asked = [page.id] + words
            return ["who": [ExplainPlace(CGRect(x: 100, y: 100, width: 40, height: 20))]]
        }
        let res = try await send("c1", "explain_play", #"{"steps":[{"say":"ここの who を見て","do":[{"type":"circle","find":"who","on":"who"}]}],"speed":1.2}"#, c)
        XCTAssertEqual(res?["state"], "done", res?["summary"]?.string ?? "")
        XCTAssertEqual(asked, ["p2", "who"])
        XCTAssertEqual(res?["data"]?["index"]?.integer, 2)
        XCTAssertEqual(res?["data"]?["state"], "playing")
        XCTAssertGreaterThan(res?["data"]?["seconds"]?.number ?? 0, 0)
        XCTAssertEqual(stage.speed, 1.2)
        XCTAssertEqual(stage.player.steps[0].pageID, "p2")
        XCTAssertEqual(stage.player.steps[0].moves[0].startsAt, 4)
        XCTAssertEqual(repo.saveCount, 0)
        XCTAssertTrue(c.0.history.isEmpty)
        // 続きを足す・止める・様子・終わり。
        let more = try await send("c2", "explain_play", #"{"steps":[{"say":"次"}]}"#, c)
        XCTAssertTrue(more?["summary"]?.string?.hasPrefix("今の解説の後ろに足しました") ?? false)
        let paused = try await send("c3", "explain_control", #"{"do":"pause"}"#, c)
        XCTAssertEqual(paused?["data"]?["state"], "paused")
        let state = try await send("c4", "explain_state", "{}", c)
        XCTAssertEqual(state?["data"]?["steps"]?.integer, 2)
        // まとめて元に戻す。後に本人の書き込みがあれば、断って何もしない。
        let undone = try await send("c4b", "explain_control", #"{"do":"undo"}"#, c)
        XCTAssertEqual(undone?["state"], "done")
        XCTAssertEqual(undone?["data"]?["marks"]?.integer, 0)
        stage.canUndo = false
        let kept = try await send("c4c", "explain_control", #"{"do":"undo"}"#, c)
        XCTAssertTrue(kept?["summary"]?.string?.contains("まとめて戻せません") ?? false)
        let gone = try await send("c4d", "explain_control", #"{"do":"clear"}"#, c)
        XCTAssertEqual(gone?["state"], "failed")
        _ = try await send("c5", "explain_control", #"{"do":"close"}"#, c)
        XCTAssertEqual(stage.closed, 1)
        let none = try await send("c6", "explain_control", #"{"do":"pause"}"#, c)
        XCTAssertEqual(none?["state"], "failed")
        XCTAssertEqual(repo.saveCount, 0)
    }

    func testPlayIsRefusedWhenItCannotBeShown() async throws {
        var doc = StudyDocument.blank(title: "英語", id: "n1")
        doc.pages = [page("p1")]
        let steps = #"{"steps":[{"say":"a"}]"#
        let repo = InMemorySecretaryRepository([doc])
        let stage = FakeStage(voice: FakeVoice())
        let none = try await send("a", "explain_play", steps + "}", center(stage, open: nil, repo: repo))
        XCTAssertTrue(none?["summary"]?.string?.contains("開いていません") ?? false)
        let open = SecretaryOpenPage(document: doc, pageIndex: 0)
        let other = try await send("b", "explain_play", steps + #","note":"n2"}"#, center(stage, open: open, repo: repo))
        XCTAssertTrue(other?["summary"]?.string?.contains("別のノート") ?? false)
        // アプリが閉じていて遅れて届いた命令は、後から急に話し出さない。
        let late = try await send("c", "explain_play", steps + "}", center(stage, open: open, repo: repo), age: 180)
        XCTAssertEqual(late?["error"], "時間切れ")
        stage.ready = false
        let hidden = try await send("d", "explain_play", steps + "}", center(stage, open: open, repo: repo))
        XCTAssertEqual(hidden?["state"], "failed")
        XCTAssertEqual(stage.player.state, .idle)
        doc.id = "locked"
        let locked = try await send("e", "explain_play", steps + "}", center(stage, open: SecretaryOpenPage(document: doc, pageIndex: 0), repo: repo))
        XCTAssertTrue(locked?["summary"]?.string?.contains("ロック") ?? false)
        // 本人が書くレイヤーをロックしていたら、書かない（指すだけならできる）。
        doc.id = "n1"
        stage.ready = true
        var settings = doc.pages[0].layerSettings
        settings.updateInkLayer(id: PageLayerSettings.baseLayerID) { $0.locked = true }
        doc.pages[0].layerSettings = settings
        let shut = SecretaryOpenPage(document: doc, pageIndex: 0)
        let noInk = try await send("f", "explain_play", #"{"steps":[{"do":[{"type":"circle","box":[0.1,0.1,0.1,0.1]}]}]}"#, center(stage, open: shut, repo: repo))
        XCTAssertTrue(noInk?["summary"]?.string?.contains("書くレイヤー") ?? false)
        let point = try await send("g", "explain_play", #"{"steps":[{"do":[{"type":"move","at":[0.1,0.1]}]}]}"#, center(stage, open: shut, repo: repo))
        XCTAssertEqual(point?["state"], "done")
    }

    func testAfterACommandForThisDeviceTheNextOneIsLookedForEverySecond() async throws {
        let repo = InMemorySecretaryRepository([])
        let c = center(FakeStage(voice: FakeVoice()), open: nil, repo: repo)
        XCTAssertFalse(c.0.isBusy)
        _ = try await send("c1", "explain_state", "{}", c)
        XCTAssertTrue(c.0.isBusy)
        // 新しい数件だけを見る見張りでも、命令は1回だけ動く。
        let writes = c.1.writes.count
        await c.0.scanNewest()
        XCTAssertEqual(c.1.writes.count, writes)
        let next = try await send("c2", "explain_state", "{}", c, newest: true)
        XCTAssertEqual(next?["state"], "done")
        now = now.addingTimeInterval(c.0.busyWindow + 1)
        XCTAssertFalse(c.0.isBusy)
    }

    private func watcher(_ transport: InMemorySecretaryTransport) -> SecretaryActionCenter {
        let stage = FakeStage(voice: FakeVoice())
        var registry = SecretaryActionRegistry.standard()
        registry.add(SecretaryExplainActions.definitions, SecretaryExplainActions.handlers(SecretaryExplainEnvironment(
            openPage: { nil }, isLocked: { _ in false }, find: { _, _ in [:] }, glyph: { _, _ in nil }, stage: { stage })))
        return SecretaryActionCenter(transport: transport, repo: InMemorySecretaryRepository([]), registry: registry)
    }

    /// 命令を置いてから、結果が書かれるまでの秒数。
    private func roundTrip(_ id: String, _ transport: InMemorySecretaryTransport) async throws -> TimeInterval {
        let began = Date()
        transport.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": "explain_state", "args": [:], "device": "ipad-1", "at": .string(SecretaryTime.jstISO(began))]))
        while transport.value(SecretaryActionCenter.resPrefix + id)?["state"] != "done", Date().timeIntervalSince(began) < 6 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return Date().timeIntervalSince(began)
    }

    /// 見張りを本当に回して、最初の命令も続きの命令も長く待たせないことを確かめる（全部の見回りは30秒おきにして、当てにしない）。
    func testTheFirstCommandAndTheNextOnesArePickedUpQuickly() async throws {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let center = watcher(transport)
        center.pollInterval = 30
        center.quickPollInterval = 0.4
        center.busyPollInterval = 0.05
        center.savesPower = { false }
        await center.start()
        defer { center.stop() }
        let first = try await roundTrip("c1", transport)
        XCTAssertLessThan(first, 1.2)
        for i in 2...6 {
            let next = try await roundTrip("c\(i)", transport)
            XCTAssertLessThan(next, 0.35)
        }
    }

    func testTheWatchSlowsDownToSavePowerAndWhenTheServerIsAway() async throws {
        let transport = InMemorySecretaryTransport(device: "ipad-1")
        let center = watcher(transport)
        center.savesPower = { false }
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: true), 3)
        XCTAssertEqual(center.nextWait(sinceScan: 13, reachable: true), 2)
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: false), 15)
        center.savesPower = { true }
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: true), 15)
        _ = try await roundTripByHand("c1", transport, center)
        XCTAssertEqual(center.nextWait(sinceScan: 0, reachable: true), 1, "解説の間は、低電力モードでも速く")
        transport.failing = true
        let away = await center.scanNewest()
        XCTAssertFalse(away)
        transport.failing = false
        // 読めなかった間に来た命令も、つながれば動く。
        let after = try await roundTripByHand("c2", transport, center)
        XCTAssertEqual(after, "done")
    }

    private func roundTripByHand(_ id: String, _ transport: InMemorySecretaryTransport, _ center: SecretaryActionCenter) async throws -> String? {
        transport.put(SecretaryActionCenter.cmdPrefix + id, .object([
            "action": "explain_state", "args": [:], "device": "ipad-1", "at": .string(SecretaryTime.jstISO(Date()))]))
        await center.scanNewest()
        return transport.value(SecretaryActionCenter.resPrefix + id)?["state"]?.string
    }

    /// 数秒おきの見張りは、サーバーにキーだけを頼む（範囲で絞る。合言葉はヘッダーだけ）。
    func testTheQuickWatchAsksTheServerForKeysOnly() async throws {
        final class Server: NotifyHTTPTransport, @unchecked Sendable {
            var requests: [URLRequest] = []
            var status = 200
            func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
                requests.append(request)
                let body = #"{"items":[{"key":"secretary:appcmd:c2"},{"key":"secretary:appcmd:c1"},{"key":"secretary:appres:c1"}]}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        let server = Server()
        let transport = HomeKVSecretaryTransport(baseURL: URL(string: "https://home.example")!, passphrase: "himitsu", device: "ipad-1", transport: server)
        let keys = try await transport.listKeys(prefix: SecretaryActionCenter.cmdPrefix, limit: 5)
        XCTAssertEqual(keys, ["secretary:appcmd:c2", "secretary:appcmd:c1"])
        let url = try XCTUnwrap(server.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "fields" }?.value, "key")
        XCTAssertEqual(items.first { $0.name == "perPage" }?.value, "5")
        XCTAssertEqual(items.first { $0.name == "filter" }?.value,
                       #"key >= "secretary:appcmd:" && key < "secretary:appcmd;" && deleted != true"#)
        XCTAssertFalse(url.absoluteString.contains("himitsu"))
        // サーバーが断ったら例外（見張りは、いつもの15秒おきに戻る）。
        server.status = 400
        do {
            _ = try await transport.listKeys(prefix: SecretaryActionCenter.cmdPrefix, limit: 5)
            XCTFail("例外になるはず")
        } catch {}
    }
}
