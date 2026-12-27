import Foundation

/// 音を鳴らす口（アプリでは AVAudioPlayer。テストではにせのもの）。
@MainActor
protocol ExplainAudioOutput: AnyObject {
    /// 始めから鳴らす。鳴らせなければ false。
    func play(_ data: Data, rate: Double) -> Bool
    func pause()
    func resume()
    func stop()
    /// いま耳に届いている所（音の中の秒）。
    var time: Double { get }
    /// 最後まで鳴った。
    var ended: Bool { get }
}

/// 自然な声を作れなかった訳（本人に見せる文）。
struct ExplainVoiceError: Error, Equatable {
    var message: String
}

/// 家のサーバーの返事を読む。
enum ExplainVoiceReply {
    static func audio(status: Int, contentType: String, body: Data) throws -> Data {
        if status == 200, contentType.hasPrefix("audio/") { return body }
        if status == 404 { throw ExplainVoiceError(message: "家のサーバーに、声を作る部品がまだありません") }
        if status == 401 || status == 403 { throw ExplainVoiceError(message: "家のサーバーの合言葉が違います") }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        throw ExplainVoiceError(message: object?["error"] as? String ?? "家のサーバーが声を作れませんでした（\(status)）")
    }
}

/// 解説を、家のサーバーで作った自然な声で話す。文ごとに先に作っておき、鳴っている位置を動きに知らせる。
/// 作れない時（上限・キーが無い・つながらない）は、この解説の終わりまで端末の読み上げに替える（途中で声が行き来しないように）。
@MainActor
final class ExplainNaturalVoice: ExplainVoice {
    typealias Load = @Sendable (_ text: String, _ voice: String?) async throws -> Data

    /// 声の名前。`automatic` はサーバーの決めた声、`device` は端末の読み上げ。
    nonisolated static let automatic = "auto"
    nonisolated static let device = "device"
    nonisolated static let names = ["Achernar", "Achird", "Algenib", "Algieba", "Alnilam", "Aoede", "Autonoe", "Callirrhoe", "Charon", "Despina",
                        "Enceladus", "Erinome", "Fenrir", "Gacrux", "Iapetus", "Kore", "Laomedeia", "Leda", "Orus", "Puck",
                        "Pulcherrima", "Rasalgethi", "Sadachbia", "Sadaltager", "Schedar", "Sulafat", "Umbriel", "Vindemiatrix",
                        "Zephyr", "Zubenelgenubi"]

    /// 声の名前。変えたら、次の文から。
    var voice = ExplainNaturalVoice.automatic
    /// 話す速さ（1 がふつう）。音は作り直さず、鳴らす速さを変える。
    var speed = 1.0
    /// 端末の読み上げに替えた訳（替えていなければ nil）。
    private(set) var trouble: String?

    /// ペン先が書き始めの所へ行く分、少し先に知らせる（秒）。
    static let lead = 0.3
    /// 声ができるのを待つ長さの上限（秒）。
    static let patience = 12.0
    /// 持っておく音の大きさの合計。
    static let maxBytes = 40 * 1024 * 1024

    private struct Key: Hashable { var text: String; var voice: String }

    private enum Phase {
        case idle
        /// 音ができるのを待っている。
        case loading(Key, waited: Double)
        case playing(ExplainClip)
        /// 端末の読み上げに任せた。
        case device
        /// 端末でも声が出ない。見こみの速さで進める。
        case silent(Double)
    }

    private let fallback: ExplainVoice
    private let output: ExplainAudioOutput
    private let load: Load
    private var phase = Phase.idle
    private var text = ""
    private var onProgress: (@MainActor (Int) -> Void)?
    private var onFinish: (@MainActor () -> Void)?
    private var reported = 0
    private var clips: [(key: Key, clip: ExplainClip)] = []
    private var queue: [Key] = []
    private var working: Key?
    /// 作り直しの番号（古い返事を捨てる）。
    private var turn = 0

    init(fallback: ExplainVoice, output: ExplainAudioOutput, load: @escaping Load) {
        self.fallback = fallback
        self.output = output
        self.load = load
    }

    var isLoading: Bool { if case .loading = phase { true } else { false } }

    // MARK: 先に作る

    /// これから話す文。順に作り始める。新しい解説のたびに呼ばれるので、前につまずいた声も、ここでもう一度試す。
    func prepare(_ texts: [String]) {
        trouble = nil
        guard voice != Self.device else { return }
        for text in texts where !text.isEmpty { want(Key(text: text, voice: voice), first: false) }
        next()
    }

    private func clip(_ key: Key) -> ExplainClip? { clips.first { $0.key == key }?.clip }

    private func want(_ key: Key, first: Bool) {
        guard clip(key) == nil, working != key else { return }
        queue.removeAll { $0 == key }
        queue.insert(key, at: first ? 0 : queue.count)
    }

    /// 1つずつ作る（頼まれた順。サーバーに一度に押しかけない）。
    private func next() {
        guard working == nil, trouble == nil, !queue.isEmpty else { return }
        let key = queue.removeFirst()
        working = key
        turn += 1
        let mine = turn, load = load
        Task { [weak self] in
            let result = await Self.make(key.text, voice: key.voice == Self.automatic ? nil : key.voice, load: load)
            self?.arrived(key, result, turn: mine)
        }
    }

    /// 音を取りに行き、文の位置と合わせる（表のスレッドを止めない）。
    private nonisolated static func make(_ text: String, voice: String?, load: Load) async -> Result<ExplainClip, ExplainVoiceError> {
        do {
            guard let clip = ExplainClip(wav: try await load(text, voice), text: text) else {
                return .failure(ExplainVoiceError(message: "届いた声を読めませんでした"))
            }
            return .success(clip)
        } catch let error as ExplainVoiceError {
            return .failure(error)
        } catch {
            return .failure(ExplainVoiceError(message: "家のサーバーから声を受け取れませんでした"))
        }
    }

    private func arrived(_ key: Key, _ result: Result<ExplainClip, ExplainVoiceError>, turn: Int) {
        guard self.turn == turn else { return }
        working = nil
        switch result {
        case .success(let clip):
            clips.append((key, clip))
            var size = clips.reduce(0) { $0 + $1.clip.data.count }
            while size > Self.maxBytes, clips.count > 1 { size -= clips.removeFirst().clip.data.count }
        case .failure(let error):
            giveUp(error.message)
        }
        next()
    }

    private func giveUp(_ message: String) {
        trouble = message
        queue = []
    }

    // MARK: 話す

    func speak(_ text: String, onProgress: @escaping @MainActor (Int) -> Void, onFinish: @escaping @MainActor () -> Void) -> Bool {
        stop()
        guard voice != Self.device, trouble == nil else {
            guard fallback.speak(text, onProgress: onProgress, onFinish: onFinish) else { return false }
            phase = .device
            return true
        }
        self.text = text
        self.onProgress = onProgress
        self.onFinish = onFinish
        let key = Key(text: text, voice: voice)
        if clip(key) == nil {
            want(key, first: true)
            next()
        }
        phase = .loading(key, waited: 0)
        return true
    }

    /// 毎フレーム呼ばれる。待っていた音ができたら鳴らし、鳴っている位置を知らせる。
    func poll(_ dt: Double) {
        switch phase {
        case .idle, .device: break
        case .loading(let key, let waited):
            if let clip = clip(key) {
                if output.play(clip.data, rate: speed) { phase = .playing(clip) } else { useDevice() }
            } else if trouble != nil {
                useDevice()
            } else if waited > Self.patience {
                // 返事が来ないまま。遅れて届いた音は、「もう一度」の時に使う。
                giveUp("声ができるまでに時間がかかりすぎました")
                useDevice()
            } else {
                phase = .loading(key, waited: waited + dt)
            }
        case .playing(let clip):
            if output.ended { return finish() }
            report(clip.offset(at: output.time + Self.lead * speed))
        case .silent(let elapsed):
            let now = elapsed + dt
            phase = .silent(now)
            report(ExplainSpeech.offset(in: text, elapsed: now))
            if now >= ExplainSpeech.seconds(text) { finish() }
        }
    }

    private func useDevice() {
        guard let onProgress, let onFinish else { return }
        phase = fallback.speak(text, onProgress: onProgress, onFinish: onFinish) ? .device : .silent(0)
    }

    private func report(_ offset: Int) {
        guard offset > reported else { return }
        reported = offset
        onProgress?(offset)
    }

    private func finish() {
        let done = onFinish
        clear()
        done?()
    }

    func pause() {
        switch phase {
        case .playing: output.pause()
        case .device: fallback.pause()
        default: break
        }
    }

    func resume() {
        switch phase {
        case .playing: output.resume()
        case .device: fallback.resume()
        default: break
        }
    }

    func stop() {
        switch phase {
        case .playing: output.stop()
        case .device: fallback.stop()
        default: break
        }
        clear()
    }

    private func clear() {
        phase = .idle
        text = ""
        onProgress = nil
        onFinish = nil
        reported = 0
    }
}
