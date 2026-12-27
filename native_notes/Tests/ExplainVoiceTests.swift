import XCTest
@testable import PrintNoteNotes

/// 解説の自然な声（音と文の位置合わせ・待つ・替える・使い回す）。音は鳴らさず、サーバーにもつながない。
@MainActor
final class ExplainVoiceTests: XCTestCase {
    /// にせの音の口。時刻はテストが進める。
    private final class FakeOutput: ExplainAudioOutput {
        var works = true
        var time = 0.0
        var ended = false
        var log: [String] = []
        func play(_ data: Data, rate: Double) -> Bool {
            guard works else { return false }
            log.append("play \(data.count) x\(rate)")
            time = 0
            ended = false
            return true
        }
        func pause() { log.append("pause") }
        func resume() { log.append("resume") }
        func stop() { log.append("stop") }
    }

    private final class FakeDevice: ExplainVoice {
        var works = true
        var spoken: [String] = []
        var log: [String] = []
        var finish: (@MainActor () -> Void)?
        func speak(_ text: String, onProgress: @escaping @MainActor (Int) -> Void, onFinish: @escaping @MainActor () -> Void) -> Bool {
            guard works else { return false }
            spoken.append(text)
            finish = onFinish
            return true
        }
        func pause() { log.append("pause") }
        func resume() { log.append("resume") }
        func stop() { log.append("stop") }
    }

    /// にせのサーバー。頼まれた文を覚え、テストが決めた返事をする。
    private actor FakeServer {
        var asked: [String] = []
        var reply: Result<Data, ExplainVoiceError>
        var held = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ reply: Result<Data, ExplainVoiceError>) { self.reply = reply }
        func hold() { held = true }
        func set(_ reply: Result<Data, ExplainVoiceError>) { self.reply = reply }
        func open() {
            held = false
            waiting.forEach { $0.resume() }
            waiting = []
        }
        func load(_ text: String, _ voice: String?) async throws -> Data {
            asked.append("\(voice ?? "-"):\(text)")
            if held { await withCheckedContinuation { waiting.append($0) } }
            return try reply.get()
        }
    }

    /// 声の区間（秒）を音にした WAV。区間のほかは、とても小さい雑音。
    private static func wav(_ spans: [(Double, Double)], length: Double, rate: Int = 8000, channels: Int = 1) -> Data {
        var body = Data()
        for i in 0..<Int(length * Double(rate)) {
            let t = Double(i) / Double(rate)
            let loud = spans.contains { $0.0 <= t && t < $0.1 }
            let v = Int16((loud ? 6000 : 8) * sin(t * 2 * .pi * 220))
            for _ in 0..<channels { withUnsafeBytes(of: v.littleEndian) { body.append(contentsOf: $0) } }
        }
        func n(_ v: Int, _ size: Int) -> Data { Data((0..<size).map { UInt8(v >> ($0 * 8) & 0xFF) }) }
        return Data("RIFF".utf8) + n(36 + body.count, 4) + Data("WAVEfmt ".utf8) + n(16, 4) + n(1, 2) + n(channels, 2) + n(rate, 4)
            + n(rate * channels * 2, 4) + n(channels * 2, 2) + n(16, 2) + Data("data".utf8) + n(body.count, 4) + body
    }

    private func settle(_ body: () async -> Bool) async {
        for _ in 0..<400 {
            if await body() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("待っても来ない")
    }

    private func make(_ server: FakeServer) -> (ExplainNaturalVoice, FakeOutput, FakeDevice) {
        let output = FakeOutput(), device = FakeDevice()
        return (ExplainNaturalVoice(fallback: device, output: output) { try await server.load($0, $1) }, output, device)
    }

    private func step(_ say: String, moves: [ExplainMove] = []) -> ExplainReadyStep {
        ExplainReadyStep(pageID: "p", pageSize: CGSize(width: 1000, height: 1400), say: say, moves: moves, pause: 0)
    }

    // MARK: 位置合わせ

    func testPausesInTheSoundMatchThePunctuation() async throws {
        // 「かな」8つ → 2秒黙る → 「かな」8つ。速さは前と後ろで違う。
        let text = "あいうえおかきく。さしすせそたちつ"
        let clip = try XCTUnwrap(ExplainClip(wav: Self.wav([(0.5, 2.5), (4.5, 5.3)], length: 6), text: text))
        XCTAssertEqual(clip.duration, 6, accuracy: 0.001)
        XCTAssertEqual(clip.offset(at: 0.4), 0)
        XCTAssertEqual(clip.offset(at: 1.55), 4, "前の区切りの真ん中")
        XCTAssertEqual(clip.offset(at: 4.4), 7, "黙っている間は進まない")
        XCTAssertEqual(clip.offset(at: 4.52), 9, "声が出たら、次の文の始まり")
        XCTAssertEqual(clip.offset(at: 4.95), 13)
        XCTAssertEqual(clip.offset(at: 9), text.utf16.count)
        for (a, b) in zip(clip.marks, clip.marks.dropFirst()) {
            XCTAssertLessThanOrEqual(a.time, b.time)
            XCTAssertLessThan(a.offset, b.offset)
        }
    }

    func testCommasWithoutAPauseAndPausesWithoutACommaDoNotShiftTheRest() async throws {
        // 「、」では黙らず、文の途中（区切りから遠い所）で息つぎをした声。「。」だけが合う。
        let stops = [1.0, 4.0], gaps: [(at: Double, length: Double)] = [(2.4, 0.2), (4.2, 0.5)]
        let pairs = ExplainAlign.match(stops, gaps, slack: 0.6)
        XCTAssertEqual(pairs.map(\.stop), [1])
        XCTAssertEqual(pairs.map(\.gap), [1])
        XCTAssertTrue(ExplainAlign.match([], gaps, slack: 1).isEmpty)
        XCTAssertTrue(ExplainAlign.marks(text: "。、", spans: [0...1]).isEmpty)
        XCTAssertTrue(ExplainAlign.marks(text: "あ", spans: []).isEmpty)
    }

    func testReadsOtherWaveShapesAndRefusesTheRest() async throws {
        XCTAssertEqual(ExplainWave(Self.wav([(0, 1)], length: 1, rate: 24000, channels: 2))?.duration ?? 0, 1, accuracy: 0.001)
        // 長さの書かれていない WAV（流しながら作った音）。
        var endless = Self.wav([(0, 1)], length: 1)
        endless.replaceSubrange(40..<44, with: [0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(ExplainWave(endless)?.duration ?? 0, 1, accuracy: 0.001)
        XCTAssertNil(ExplainWave(Data()))
        XCTAssertNil(ExplainWave(Data(repeating: 0, count: 400)))
        XCTAssertNil(ExplainWave(Self.wav([(0, 1)], length: 1).prefix(30)))
        XCTAssertNil(ExplainClip(wav: Self.wav([], length: 0), text: "あ"))
    }

    // MARK: 話す

    func testLinesWaitForTheSoundAndFollowIt() async throws {
        let server = FakeServer(.success(Self.wav([(0, 2)], length: 2)))
        await server.hold()
        let (voice, output, device) = make(server)
        let player = ExplainPlayer(voice: voice)
        let line = ExplainMove(kind: .draw(.ink([[CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]], width: 2), argb: 0), startsAt: 5)
        player.append([step("あいうえおかきくけこ", moves: [line]), step("つぎ")])
        for _ in 0..<60 { player.advance(1.0 / 60) }
        XCTAssertTrue(voice.isLoading)
        XCTAssertNil(player.cursor, "声ができるまで、線も始めない")
        await server.open()
        // 2つ目の文も、話す前に作っておく。
        await settle { await server.asked == ["-:あいうえおかきくけこ", "-:つぎ"] }
        player.advance(1.0 / 60)
        XCTAssertEqual(output.log.count, 1)
        output.time = 0.6
        for _ in 0..<30 { player.advance(1.0 / 60) }
        XCTAssertTrue(player.marks.isEmpty, "「か」は1秒の所")
        output.time = 0.75
        for _ in 0..<30 { player.advance(1.0 / 60) }
        XCTAssertEqual(player.marks.count, 1, "書き始めへ行く分だけ、先に動く")
        for _ in 0..<120 { player.advance(1.0 / 60) }
        XCTAssertEqual(player.index, 0, "声が終わるまで次へ行かない")
        player.pause()
        XCTAssertEqual(output.log.last, "pause")
        player.resume()
        XCTAssertEqual(output.log.last, "resume")
        output.ended = true
        for _ in 0..<3 { player.advance(1.0 / 60) }
        XCTAssertEqual(player.index, 1)
        XCTAssertTrue(device.spoken.isEmpty)
        // もう一度聞いても、作り直さない。
        player.back()
        player.advance(1.0 / 60)
        player.advance(1.0 / 60)
        let asked = await server.asked.count
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(output.log.filter { $0.hasPrefix("play") }.count, 3)
    }

    func testChangesToTheDeviceVoiceForTheRestWhenTheLimitIsReached() async throws {
        let server = FakeServer(.failure(ExplainVoiceError(message: "上限")))
        let (voice, output, device) = make(server)
        let player = ExplainPlayer(voice: voice)
        player.append([step("一つ目"), step("二つ目")])
        await settle { player.advance(1.0 / 60); return !device.spoken.isEmpty }
        XCTAssertEqual(voice.trouble, "上限")
        XCTAssertFalse(voice.isLoading)
        device.finish?()
        for _ in 0..<3 { player.advance(1.0 / 60) }
        XCTAssertEqual(device.spoken, ["一つ目", "二つ目"])
        player.pause()
        XCTAssertEqual(device.log.last, "pause")
        XCTAssertTrue(output.log.isEmpty)
        let asked = await server.asked.count
        XCTAssertEqual(asked, 1, "断られたら、続けて頼まない")
        // 次の解説では、もう一度試す。
        await server.set(.success(Self.wav([(0, 1)], length: 1)))
        player.replace(with: [step("三つ目")])
        await settle { player.advance(1.0 / 60); return !output.log.isEmpty }
        XCTAssertNil(voice.trouble)
    }

    func testDoesNotWaitForeverAndGoesOnWithoutAnySound() async throws {
        let server = FakeServer(.success(Self.wav([(0, 1)], length: 1)))
        await server.hold()
        let (voice, output, device) = make(server)
        device.works = false
        let player = ExplainPlayer(voice: voice)
        player.append([step("あいうえおかき")])
        for _ in 0..<Int(ExplainNaturalVoice.patience * 60) + 5 { player.advance(1.0 / 60) }
        XCTAssertFalse(voice.isLoading)
        XCTAssertNotNil(voice.trouble)
        XCTAssertEqual(player.state, .playing)
        for _ in 0..<90 { player.advance(1.0 / 60) }
        XCTAssertEqual(player.state, .finished, "声が出なくても、字幕の速さで終わりまで進む")
        await server.open()
        XCTAssertTrue(output.log.isEmpty)
    }

    func testChosenVoiceAndMutingDecideWhatIsAsked() async throws {
        let server = FakeServer(.success(Self.wav([(0, 1)], length: 1)))
        let (voice, output, device) = make(server)
        let player = ExplainPlayer(voice: voice)
        player.setSpeaksAloud(false)
        player.append([step("字幕だけ")])
        for _ in 0..<200 { player.advance(1.0 / 60) }
        XCTAssertEqual(player.state, .finished)
        player.setSpeaksAloud(true)
        voice.voice = ExplainNaturalVoice.device
        player.append([step("端末")])
        player.advance(1.0 / 60)
        XCTAssertEqual(device.spoken, ["端末"])
        var asked = await server.asked
        XCTAssertEqual(asked, [], "字幕だけ・端末の声では、文字数を使わない")
        voice.voice = "Aoede"
        voice.speed = 1.2
        player.replace(with: [step("名前")])
        await settle { player.advance(1.0 / 60); return !output.log.isEmpty }
        asked = await server.asked
        XCTAssertEqual(asked, ["Aoede:名前"])
        XCTAssertTrue(output.log[0].hasSuffix("x1.2"))
    }

    func testServerReplies() async throws {
        func message(_ status: Int, _ type: String, _ body: String) -> String {
            do { _ = try ExplainVoiceReply.audio(status: status, contentType: type, body: Data(body.utf8)); return "" } catch {
                return (error as? ExplainVoiceError)?.message ?? "?"
            }
        }
        XCTAssertEqual(message(200, "audio/wav", "RIFF"), "")
        XCTAssertEqual(message(429, "application/json", #"{"error":"上限まで使いました","code":"limit"}"#), "上限まで使いました")
        XCTAssertTrue(message(404, "text/plain", "").contains("部品"))
        XCTAssertTrue(message(401, "application/json", "{}").contains("合言葉"))
        XCTAssertTrue(message(200, "application/json", "{}").contains("200"))
    }
}
