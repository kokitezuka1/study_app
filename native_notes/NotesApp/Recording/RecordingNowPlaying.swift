import Foundation
import MediaPlayer

/// ロック画面・コントロールセンター・イヤホンのボタンから届く操作。
enum RecordingRemoteAction: Sendable, Equatable {
    case play
    case pause
    case toggle
    case skipForward
    case skipBackward
    case seek
}

/// 録音の再生を、ロック画面・コントロールセンター・イヤホンの操作につなぐ
/// （`MPNowPlayingInfoCenter` と `MPRemoteCommandCenter`）。
///
/// - 再生を始めた `RecordingPlayer` を「いま鳴っているもの」にし、題・長さ・位置・速さを出す。
///   位置は再生の速さからシステムが進めるので、0.1秒ごとには書かない（再生・一時停止・位置を変えた時だけ）。
/// - 再生・一時停止・15秒戻る/進む・位置の変更を、その `RecordingPlayer` に渡す。
/// - 止めた（音声を外した）ら表示を消し、ボタンを使えなくする。
/// - 裏での再生は Info.plist の `UIBackgroundModes` の `audio`（前から入っている）。新しい権限は使わない。
@MainActor
final class RecordingNowPlaying {
    static let shared = RecordingNowPlaying()

    /// ロック画面の「15秒戻る/進む」（一覧・詳しい画面のボタンと同じ）。
    nonisolated static let skipInterval: TimeInterval = 15

    private weak var player: RecordingPlayer?
    private var commandsInstalled = false

    private init() {}

    /// いま操作を受けるプレーヤー（テスト用）。
    var currentPlayer: RecordingPlayer? { player }

    // MARK: RecordingPlayer から呼ぶ

    /// 再生・一時停止・位置・速さが変わった。
    func update(_ player: RecordingPlayer) {
        guard player.isLoaded else {
            clear(player)
            return
        }
        // 別のプレーヤーが鳴っている間は、止まっているプレーヤーの変化で表示を奪わない。
        if let current = self.player, current !== player, current.isPlaying, !player.isPlaying { return }
        self.player = player
        installCommandsIfNeeded()
        setCommandsEnabled(true)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = Self.info(
            title: Self.title(for: player.loadedURL),
            duration: player.duration,
            elapsed: player.currentTime,
            rate: player.isPlaying ? Double(player.rate) : 0
        )
    }

    /// 音声を外した。いま操作を受けているプレーヤーなら、表示を消してボタンを使えなくする。
    func clear(_ player: RecordingPlayer) {
        guard self.player == nil || self.player === player else { return }
        self.player = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if commandsInstalled { setCommandsEnabled(false) }
    }

    // MARK: 表示の中身

    /// ロック画面に出す中身（純粋な関数。テストで見る）。
    nonisolated static func info(title: String, duration: TimeInterval, elapsed: TimeInterval, rate: Double) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "プリントノート",
            MPMediaItemPropertyPlaybackDuration: NSNumber(value: max(duration, 0)),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: NSNumber(value: min(max(elapsed, 0), max(duration, 0))),
            MPNowPlayingInfoPropertyPlaybackRate: NSNumber(value: rate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: NSNumber(value: 1.0),
            MPNowPlayingInfoPropertyMediaType: NSNumber(value: MPNowPlayingInfoMediaType.audio.rawValue),
        ]
    }

    /// 音声ファイルから録音の題（名前が無ければ「12/11 の録音」）。見つからなければ「録音」。
    private static func title(for url: URL?) -> String {
        guard let url else { return "録音" }
        let name = url.lastPathComponent
        return RecordingStore.shared.allRecordings().first { $0.fileName == name }?.detailTitle() ?? "録音"
    }

    // MARK: 操作

    /// 届いた操作を、いまのプレーヤーに当てる。当てられなければ false。
    func perform(_ action: RecordingRemoteAction, position: TimeInterval? = nil) -> Bool {
        guard let player, player.isLoaded else { return false }
        switch action {
        case .play: player.play()
        case .pause: player.pause()
        case .toggle: player.toggle()
        case .skipForward: player.skip(by: Self.skipInterval)
        case .skipBackward: player.skip(by: -Self.skipInterval)
        case .seek:
            guard let position else { return false }
            player.seek(to: position)
        }
        return true
    }

    private func installCommandsIfNeeded() {
        guard !commandsInstalled else { return }
        commandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        _ = center.playCommand.addTarget(handler: Self.handler(.play))
        _ = center.pauseCommand.addTarget(handler: Self.handler(.pause))
        _ = center.togglePlayPauseCommand.addTarget(handler: Self.handler(.toggle))
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        _ = center.skipForwardCommand.addTarget(handler: Self.handler(.skipForward))
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        _ = center.skipBackwardCommand.addTarget(handler: Self.handler(.skipBackward))
        _ = center.changePlaybackPositionCommand.addTarget(handler: Self.handler(.seek))
    }

    private func setCommandsEnabled(_ enabled: Bool) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = enabled
        center.pauseCommand.isEnabled = enabled
        center.togglePlayPauseCommand.isEnabled = enabled
        center.skipForwardCommand.isEnabled = enabled
        center.skipBackwardCommand.isEnabled = enabled
        center.changePlaybackPositionCommand.isEnabled = enabled
    }

    /// システムが呼ぶ受け口。メインのスレッドで呼ばれる（そうでなければメインへ回す）。
    nonisolated private static func handler(_ action: RecordingRemoteAction) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        return { event in
            let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            let done: Bool
            if Thread.isMainThread {
                done = MainActor.assumeIsolated { RecordingNowPlaying.shared.perform(action, position: position) }
            } else {
                done = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { RecordingNowPlaying.shared.perform(action, position: position) }
                }
            }
            return done ? .success : .noActionableNowPlayingItem
        }
    }
}
