import AVFoundation
import Foundation

/// 録音の再生（一覧と詳しい画面がそれぞれ1つ持つ）。
/// 終わりまで行ったら、止めて頭に戻す（今のアプリと同じ）。電話などが来たら止まる。
/// 再生中はロック画面・コントロールセンターにも出て、そこから操作できる（RecordingNowPlaying）。
@MainActor
final class RecordingPlayer: NSObject {
    /// 再生・一時停止・位置が変わった（再生中は0.1秒ごと）。
    var onChange: (() -> Void)?

    private var player: AVAudioPlayer?
    private(set) var loadedURL: URL?
    private var ticker: Timer?
    private var interruptionObserver: NSObjectProtocol?

    var isLoaded: Bool { player != nil }
    var isPlaying: Bool { player?.isPlaying ?? false }
    var currentTime: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }

    /// 再生の速さ（0.75〜2）。
    var rate: Float = 1 {
        didSet {
            player?.rate = rate
            if player != nil { RecordingNowPlaying.shared.update(self) }
        }
    }

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.stopTicker()
                if self.isLoaded { RecordingNowPlaying.shared.update(self) }
                self.onChange?()
            }
        }
    }

    /// 音声を読み込む（同じファイルなら何もしない）。
    func load(url: URL) throws {
        if loadedURL == url, player != nil { return }
        stop()
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        player.enableRate = true
        player.rate = rate
        player.prepareToPlay()
        self.player = player
        loadedURL = url
        onChange?()
    }

    func play() {
        guard let player else { return }
        activateSession()
        player.rate = rate
        if player.play() { startTicker() }
        RecordingNowPlaying.shared.update(self)
        onChange?()
    }

    func pause() {
        player?.pause()
        stopTicker()
        if player != nil { RecordingNowPlaying.shared.update(self) }
        onChange?()
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        player.currentTime = PlaybackMath.clamp(time, duration: player.duration)
        RecordingNowPlaying.shared.update(self)
        onChange?()
    }

    func skip(by delta: TimeInterval) {
        seek(to: PlaybackMath.skip(from: currentTime, by: delta, duration: duration))
    }

    /// その時刻から再生する（文字起こしの行を押した時）。
    func play(from time: TimeInterval) {
        seek(to: time)
        if !isPlaying { play() }
    }

    /// 止めて、読み込んだ音声を外す。
    func stop() {
        player?.stop()
        player?.delegate = nil
        player = nil
        loadedURL = nil
        stopTicker()
        releaseSession()
        RecordingNowPlaying.shared.clear(self)
        onChange?()
    }

    // MARK: 中の処理

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        // 録音中は録音の設定（playAndRecord）のまま鳴らす。
        if !NoteRecorder.shared.isRecording {
            try? session.setCategory(.playback, mode: .spokenAudio)
        }
        try? session.setActive(true)
    }

    private func releaseSession() {
        guard !NoteRecorder.shared.isRecording else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.onChange?() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    fileprivate func didFinish() {
        player?.pause()
        player?.currentTime = 0
        stopTicker()
        if player != nil { RecordingNowPlaying.shared.update(self) }
        onChange?()
    }
}

extension RecordingPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.didFinish() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.didFinish() }
    }
}
