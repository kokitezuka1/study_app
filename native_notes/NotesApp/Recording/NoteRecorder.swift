import AVFoundation
import Foundation

/// 授業の録音。アプリ全体で1つだけ録音できる（別のノートを開いても録音は続く）。
///
/// 今のアプリ（note_recorder.dart）と同じく AAC・22.05kHz・モノラル・64kbps の m4a を
/// `Documents/recordings/<ノートの id>_<ミリ秒>.m4a` に書く。
/// - 電話・Siri などで止まったら一時停止にし、終わってシステムが「続けてよい」と言えば続ける。
/// - 自分で一時停止・再開もできる（ボイスメモと同じ）。止まっていた時間は長さに入れない。
/// - 裏に回っても録音は続く（Info.plist の UIBackgroundModes に audio が要る）。
@MainActor
final class NoteRecorder: NSObject {
    static let shared = NoteRecorder()

    /// 録音を始めた・止めた・一時停止した・再開した。
    static let stateDidChange = Notification.Name("NoteRecorderStateDidChange")
    /// 録音中、0.1秒ごと（経過時間と音の大きさの表示用）。
    static let didTick = Notification.Name("NoteRecorderDidTick")
    /// 録音を保存した（userInfo["recording"] に NoteRecording は入れない。`lastSaved` を見る）。
    static let didSave = Notification.Name("NoteRecorderDidSave")

    enum StartError: LocalizedError {
        case alreadyRecording
        case permissionDenied
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .alreadyRecording: return "いまは別の録音をしています"
            case .permissionDenied: return "マイクを使えません。設定アプリでマイクの使用を許可してください"
            case .failed(let reason): return "録音を始められませんでした（\(reason)）"
            }
        }
    }

    /// 保存先（テストや別の保存先で差し替えられる）。
    var store: RecordingStore { storeOverride ?? RecordingStore.shared }
    var storeOverride: RecordingStore?

    private var recorder: AVAudioRecorder?
    private var fileName: String?
    private var pageIndex = 0
    private var clock = RecordingClock()
    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []
    /// 電話などで止まっている（自分で止めた一時停止とは別）。
    private(set) var isInterrupted = false
    /// 最後に保存した録音。
    private(set) var lastSaved: NoteRecording?
    /// 今の音の大きさ（0〜1）。
    private(set) var level: Float = 0

    /// 録音しているノート。
    private(set) var recordingDocID: String?

    var isRecording: Bool { clock.isStarted }
    var isPaused: Bool { clock.isPaused }
    var elapsed: TimeInterval { clock.elapsed(at: Date()) }

    private override init() {
        super.init()
        observeSession()
    }

    // MARK: 始める・止める

    /// 録音を始める。マイクの許可が無ければ尋ね、断られたら permissionDenied。
    func start(docID: String, pageIndex: Int) async throws {
        guard !isRecording else { throw StartError.alreadyRecording }
        guard await Self.requestPermission() else { throw StartError.permissionDenied }
        guard !isRecording else { throw StartError.alreadyRecording }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            throw StartError.failed(error.localizedDescription)
        }

        let now = Date()
        let name = NoteRecording.makeFileName(docID: docID, startedAt: now)
        let url = store.fileURL(fileName: name)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 22_050.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            throw StartError.failed(error.localizedDescription)
        }
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else {
            try? FileManager.default.removeItem(at: url)
            throw StartError.failed("マイクを開けませんでした")
        }
        self.recorder = recorder
        fileName = name
        recordingDocID = docID
        self.pageIndex = pageIndex
        isInterrupted = false
        clock.start(at: now)
        startTicker()
        postState()
    }

    /// 録音を止めて保存する。録音していなければ nil。
    @discardableResult
    func stop() -> NoteRecording? {
        guard let startedAt = clock.startedAt, let fileName, let docID = recordingDocID else { return nil }
        let measured = clock.elapsed(at: Date())
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        stopTicker()
        let saved = NoteRecording(
            id: NoteRecording.makeID(startedAt: startedAt),
            docID: docID,
            fileName: fileName,
            startedAt: startedAt,
            durationMilliseconds: Int((Self.fileDuration(store.fileURL(fileName: fileName)) ?? measured) * 1000),
            pageIndex: pageIndex
        )
        clock.reset()
        self.fileName = nil
        recordingDocID = nil
        isInterrupted = false
        level = 0
        deactivateSession()
        store.add(saved)
        lastSaved = saved
        postState()
        NotificationCenter.default.post(name: Self.didSave, object: self)
        RecordingInsights.shared.recordingSaved(saved)
        return saved
    }

    /// 自分で一時停止する。
    func pause() {
        guard isRecording, !isPaused else { return }
        recorder?.pause()
        clock.pause(at: Date())
        level = 0
        postState()
    }

    /// 一時停止から続ける（電話などで止まった後も）。
    func resume() {
        guard isRecording, isPaused else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            return
        }
        guard recorder?.record() == true else { return }
        isInterrupted = false
        clock.resume(at: Date())
        postState()
    }

    /// ノートを消すとき、そのノートを録音中なら止める（保存はするが、すぐ後に消される）。
    func stopIfRecording(docID: String) {
        if recordingDocID == docID { stop() }
    }

    // MARK: 許可

    static var permissionGranted: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    static func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        @unknown default: return false
        }
    }

    // MARK: 中の処理

    /// 音声ファイルの実際の長さ（読めなければ nil）。
    private static func fileDuration(_ url: URL) -> TimeInterval? {
        guard let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0 else { return nil }
        return player.duration
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        if let recorder, recorder.isRecording {
            recorder.updateMeters()
            level = RecordingLevel.normalized(decibels: recorder.averagePower(forChannel: 0))
        } else {
            level = 0
        }
        NotificationCenter.default.post(name: Self.didTick, object: self)
    }

    private func postState() {
        NotificationCenter.default.post(name: Self.stateDidChange, object: self)
    }

    private func deactivateSession() {
        // 再生中なら、再生の側が自分の設定にする。
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            guard let self else { return }
            MainActor.assumeIsolated { self.handleInterruption(typeRaw: type, optionsRaw: options) }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // 音声の仕組みが作り直されると録音は続けられない。ここまでを保存する。
            MainActor.assumeIsolated { self.handleUnexpectedStop() }
        })
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard isRecording, let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            // システムが録音を止めている。経過時間も止める。
            if !isPaused {
                clock.pause(at: Date())
                isInterrupted = true
                level = 0
                postState()
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            if isInterrupted, options.contains(.shouldResume) {
                resume()
            }
        @unknown default:
            break
        }
    }

    fileprivate func handleUnexpectedStop() {
        guard isRecording else { return }
        stop()
    }
}

extension NoteRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in self.handleUnexpectedStop() }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        // 自分で止めた時は delegate を外してから stop するので、ここに来るのはシステムが止めた時。
        Task { @MainActor in self.handleUnexpectedStop() }
    }
}
