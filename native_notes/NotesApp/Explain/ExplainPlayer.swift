import CoreGraphics
import Foundation

/// 解説を声に出す口（アプリでは端末の読み上げ。テストではにせのもの）。
@MainActor
protocol ExplainVoice: AnyObject {
    /// 話し始める。話せなければ false（字幕だけで進める）。
    /// onProgress は話している位置（文の中の UTF-16 の位置）、onFinish は話し終わり。止めた時は、どちらも呼ばない。
    func speak(_ text: String, onProgress: @escaping @MainActor (Int) -> Void, onFinish: @escaping @MainActor () -> Void) -> Bool
    func pause()
    func resume()
    func stop()
    /// これから話す文（声を先に作っておけるように）。
    func prepare(_ texts: [String])
    /// 声ができるのを待っている間 true（動きも始めずに待つ）。
    var isLoading: Bool { get }
    /// 再生中に毎フレーム呼ぶ。
    func poll(_ dt: Double)
}

/// すぐ話せて、進み具合を自分から知らせる声（端末の読み上げ）には要らないもの。
extension ExplainVoice {
    func prepare(_ texts: [String]) {}
    var isLoading: Bool { false }
    func poll(_ dt: Double) {}
}

/// 解説の再生（時間と順番だけ。画面には触れない）。
///
/// 手順ごとに、話す文と動きを同時に始める。動きは書いた順に1つずつ。`startsAt` のある動きは、声がその語まで来るのを待つ。
/// 両方終わったら間をおいて次の手順へ。画面は、毎フレーム `advance` を呼んで `cursor`・`marks` を描く。
@MainActor
final class ExplainPlayer {
    enum State: String, Sendable { case idle, playing, paused, finished }

    private(set) var state = State.idle
    private(set) var steps: [ExplainReadyStep] = []
    /// 今の手順（steps の番号）。
    private(set) var index = 0
    /// カーソル（今の手順のページの画像座標）。無ければ出さない。
    private(set) var cursor: CGPoint?
    private(set) var cursorPageID: String?
    /// 画面に重ねている書き込み（書いている途中のものと、ノートに入れたばかりのもの）。
    private(set) var marks: [ExplainMark] = []
    /// もうノートに入れた書き込み（ExplainMark.key）。「もう一度」で書いて見せても、2回は入れない。
    private(set) var written: Set<String> = []
    /// この解説で書いた数（ノートに入れたもの＋これから入れるもの）。
    var markCount: Int { written.union(marks.map(\.key)).count }
    /// 声を出すか（出さなければ、字幕の長さに合わせて進む）。
    private(set) var speaksAloud = true
    /// カーソルを滑らせずに移す（視差効果を減らす設定）。
    var reducesMotion = false
    /// 新しい手順・動きを始めた時（ページをめくる・見える所へ動かすのに使う）。
    var onStep: ((ExplainReadyStep) -> Void)?
    var onFocus: ((ExplainMove, ExplainReadyStep) -> Void)?
    var onStateChange: (() -> Void)?

    /// 覚えておく手順の数（長い会話で増え続けないように）。
    static let maxKept = 200

    private let voice: ExplainVoice
    private var serial = 0
    /// これまでに前から捨てた手順の数（手順の通し番号を変えないため）。
    private var dropped = 0
    /// 何回目の解説か（書き込みの key が前の解説と重ならないため）。
    private(set) var run = 0
    private var started = false
    private var elapsed = 0.0
    private var spoken = 0
    private var speechDone = true
    private var usesVoice = false
    private var silence = 0.0
    private var moveIndex = 0
    /// 今の動きの、書き始めへ行くまで（nil なら、まだ始めていない）。
    private var travel: (from: CGPoint, to: CGPoint, elapsed: Double, duration: Double)?
    private var moveElapsed = 0.0
    private var moveBegan = false
    private var tail = 0.0
    /// 話し始めた回（止めた・飛ばした後に届いた古い知らせを捨てる）。
    private var utterance = 0

    init(voice: ExplainVoice) { self.voice = voice }

    var currentStep: ExplainReadyStep? { steps.indices.contains(index) ? steps[index] : nil }
    /// 残りのおよその長さ（秒）。
    var remainingSeconds: Double {
        guard state == .playing || state == .paused, index < steps.count else { return 0 }
        let rest = steps[index...].reduce(0) { $0 + $1.estimatedSeconds }
        return max(0, rest - (started ? elapsed : 0))
    }

    // MARK: 操作

    /// 今の解説の後ろに足す（止まっていれば始める）。一時停止の間は、足すだけで動かさない。
    func append(_ new: [ExplainReadyStep]) {
        guard !new.isEmpty else { return }
        if speaksAloud { voice.prepare(new.map(\.say)) }
        if state == .idle || state == .finished { index = steps.count }
        steps += new
        if steps.count > Self.maxKept {
            let drop = min(steps.count - Self.maxKept, index)
            steps.removeFirst(drop)
            index -= drop
            dropped += drop
            for i in marks.indices { marks[i].step -= drop }
        }
        if state == .idle || state == .finished {
            resetStep()
            set(.playing)
        }
    }

    /// 今の解説をやめて、新しく始める（ノートに入れた書き込みは残る）。
    func replace(with new: [ExplainReadyStep]) {
        stopVoice()
        startRun()
        marks = []
        steps = []
        index = 0
        state = .idle
        append(new)
    }

    func pause() {
        guard state == .playing else { return }
        if usesVoice, !speechDone { voice.pause() }
        set(.paused)
    }

    func resume() {
        guard state == .paused else { return }
        if usesVoice, !speechDone { voice.resume() }
        set(.playing)
    }

    /// 終わりにする（カーソルは消す）。
    func stop() {
        stopVoice()
        startRun()
        steps = []
        index = 0
        cursor = nil
        cursorPageID = nil
        resetStep()
        set(.idle)
    }

    /// 画面に重ねている書き込みを消す（ノートに入れたものには触れない）。
    func clearMarks() { marks = [] }

    /// 重ねていた書き込みを外す（ノートに入れて、そちらで見えるようになったもの）。
    func removeMarks(ids: Set<Int>) { marks.removeAll { ids.contains($0.id) } }

    /// ノートに入れた。
    func didWrite(_ keys: [String]) { written.formUnion(keys) }

    /// ノートに入れた書き込みを、まとめて元に戻した（もう一度見せたら、また入れる）。
    func forgetWritten() { written = [] }

    /// 新しい解説の始まり（前の書き込みとは、別にまとめて戻せるようにする）。
    func startRun() {
        run += 1
        written = []
    }

    /// もう一度: 今の手順の頭から。始めてすぐ（1.5秒より前）なら、1つ前の手順から。
    func back() {
        guard !steps.isEmpty else { return }
        stopVoice()
        if state == .finished {
            index = steps.count - 1
        } else if elapsed < 1.5, index > 0 {
            index -= 1
        }
        index = min(max(index, 0), steps.count - 1)
        marks.removeAll { $0.step >= index }
        resetStep()
        set(.playing)
    }

    func setSpeaksAloud(_ on: Bool) {
        guard speaksAloud != on else { return }
        speaksAloud = on
        // 話している途中で消したら、残りは字幕の長さに合わせて進める。途中で入れた時は、次の手順から話す。
        if !on, usesVoice, !speechDone {
            let at = spoken
            stopVoice()
            usesVoice = false
            speechDone = false
            if let step = currentStep { elapsed = Self.time(in: step.say, offset: at) }
        }
        onStateChange?()
    }

    // MARK: 進める

    func advance(_ dt: Double) {
        guard state == .playing, let step = currentStep, dt > 0 else { return }
        // 画面が固まった後に、まとめて飛ばさない。
        let dt = min(dt, 0.25)
        if !started {
            begin(step)
            // begin の中で止められていることがある（ページが無くなったなど）。
            guard state == .playing else { return }
        }
        if usesVoice, !speechDone {
            voice.poll(dt)
            // 声ができるまでは、線も始めない。
            guard !voice.isLoading else { return }
        }
        elapsed += dt
        updateSpeech(step, dt)
        advanceMoves(step, dt)
        if speechDone, moveIndex >= step.moves.count {
            tail += dt
            if tail >= step.pause { next() }
        }
    }

    private func begin(_ step: ExplainReadyStep) {
        started = true
        if cursorPageID != step.pageID { cursor = nil }
        cursorPageID = step.pageID
        speechDone = step.say.isEmpty
        onStep?(step)
        guard !step.say.isEmpty, speaksAloud, state == .playing else { return }
        utterance += 1
        let mine = utterance
        usesVoice = voice.speak(step.say, onProgress: { [weak self] at in
            guard let self, self.utterance == mine else { return }
            self.spoken = max(self.spoken, at)
            self.silence = 0
        }, onFinish: { [weak self] in
            guard let self, self.utterance == mine else { return }
            self.speechDone = true
            self.spoken = step.say.utf16.count
        })
    }

    private func updateSpeech(_ step: ExplainReadyStep, _ dt: Double) {
        guard !speechDone else { return }
        if usesVoice {
            // 声の知らせが来なくなったら（読み上げが止められたなど）、そこで待ち続けない。
            silence += dt
            if silence > max(5, ExplainSpeech.seconds(step.say) * 2) {
                stopVoice()
                speechDone = true
                spoken = step.say.utf16.count
            }
        } else {
            spoken = max(spoken, ExplainSpeech.offset(in: step.say, elapsed: elapsed))
            if elapsed >= ExplainSpeech.seconds(step.say) {
                speechDone = true
                spoken = step.say.utf16.count
            }
        }
    }

    private func advanceMoves(_ step: ExplainReadyStep, _ dt: Double) {
        guard moveIndex < step.moves.count else { return }
        let move = step.moves[moveIndex]
        if !moveBegan {
            if let at = move.startsAt, spoken < at, !speechDone { return }
            moveBegan = true
            moveElapsed = 0
            if move.focus != nil { onFocus?(move, step) }
            if let target = startPoint(move) {
                let from = cursor ?? target
                let ratio = Double(hypot(target.x - from.x, target.y - from.y) / max(step.pageSize.width, 1))
                let duration: Double = reducesMotion || ratio < 0.002 ? 0 : min(0.2 + ratio * 0.7, 0.8)
                travel = (from, target, 0, duration)
            }
        }
        if var t = travel {
            t.elapsed += dt
            if t.elapsed < t.duration {
                let k = Self.ease(t.elapsed / t.duration)
                cursor = CGPoint(x: t.from.x + (t.to.x - t.from.x) * k, y: t.from.y + (t.to.y - t.from.y) * k)
                travel = t
                return
            }
            cursor = t.to
            travel = nil
            if case .draw(let shape, let argb) = move.kind {
                serial += 1
                marks.append(ExplainMark(id: serial, pageID: step.pageID, shape: shape, argb: argb, step: index,
                                         key: "\(run)-\(dropped + index)-\(moveIndex)"))
            }
        }
        moveElapsed += dt
        let duration = move.duration(page: step.pageSize)
        let progress = duration > 0 ? min(moveElapsed / duration, 1) : 1
        if case .draw = move.kind, let last = marks.indices.last, marks[last].id == serial {
            marks[last].progress = progress
            cursor = marks[last].tip(at: progress)
        }
        guard progress >= 1 else { return }
        moveIndex += 1
        moveBegan = false
        travel = nil
    }

    private func startPoint(_ move: ExplainMove) -> CGPoint? {
        switch move.kind {
        case .move(let point): return point
        case .draw(let shape, _): return ExplainMark(id: 0, pageID: "", shape: shape, argb: 0, step: 0).start
        default: return nil
        }
    }

    private func next() {
        index += 1
        resetStep()
        if index >= steps.count {
            cursor = nil
            set(.finished)
        }
    }

    private func resetStep() {
        started = false
        elapsed = 0
        spoken = 0
        speechDone = true
        usesVoice = false
        silence = 0
        moveIndex = 0
        moveBegan = false
        moveElapsed = 0
        travel = nil
        tail = 0
    }

    private func stopVoice() {
        utterance += 1
        voice.stop()
    }

    private func set(_ new: State) {
        guard state != new else { return }
        state = new
        onStateChange?()
    }

    private static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    private static func time(in text: String, offset: Int) -> Double {
        var time = 0.0, at = 0
        for character in text {
            if at >= offset { break }
            time += ExplainSpeech.seconds(character)
            at += character.utf16.count
        }
        return time
    }
}
