import Foundation

/// ハイブリッド論理時計（HLC）。同期の「部品ごとの版」に使う（今のアプリの hlc.dart と同じ形）。
///
/// 版は文字列 `"<ミリ秒13桁>-<カウンタ4桁>-<端末id>"`。文字列の大小がそのまま新旧になる。
/// 版が無い古いデータは `"0"`（どの版より古い）。
/// - `tick()` この端末で何かを直したとき。必ず前の版より大きいものを返す。
/// - `observe(_:)` 他の端末の版を受け取ったとき。以後の `tick()` はそれより大きくなる。
final class HybridLogicalClock: @unchecked Sendable {
    /// 版が無いことを表す。
    static let zero = "0"

    private let lock = NSLock()
    private var _device: String
    private let now: @Sendable () -> Int64
    private var ms: Int64 = 0
    private var counter: Int = 0
    private var _onAdvance: (@Sendable (String) -> Void)?

    init(device: String = "local", now: (@Sendable () -> Int64)? = nil) {
        _device = device
        self.now = now ?? { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
    }

    var device: String {
        get { lock.withLock { _device } }
        set { lock.withLock { _device = newValue } }
    }

    /// 進むたびに呼ばれる（直近の値を保存する用）。
    var onAdvance: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onAdvance } }
        set { lock.withLock { _onAdvance = newValue } }
    }

    /// 今の値（まだ一度も進めていなければ zero）。
    var current: String {
        lock.withLock { ms == 0 ? Self.zero : Self.format(ms, counter, _device) }
    }

    static func format(_ ms: Int64, _ counter: Int, _ device: String) -> String {
        let m = String(ms)
        let c = String(counter)
        return String(repeating: "0", count: max(0, 13 - m.count)) + m + "-"
            + String(repeating: "0", count: max(0, 4 - c.count)) + c + "-" + device
    }

    /// ミリ秒から作る版（古い端末が送ったデータの「いつ送ったか」を版にする用）。
    static func fromMillis(_ ms: Int64, device: String = "legacy") -> String {
        format(ms, 0, device)
    }

    /// 保存しておいた値から復元する。今より小さければ無視する（逆戻りしない）。
    func restore(_ value: String?) {
        guard let parsed = Self.parse(value) else { return }
        lock.withLock { absorb(parsed.ms, parsed.counter) }
    }

    /// この端末の出来事に新しい版を付ける。
    func tick() -> String {
        let (value, callback): (String, (@Sendable (String) -> Void)?) = lock.withLock {
            let pt = now()
            if pt > ms {
                ms = pt
                counter = 0
            } else {
                counter += 1
                if counter > 9999 {
                    ms += 1
                    counter = 0
                }
            }
            return (Self.format(ms, counter, _device), _onAdvance)
        }
        callback?(value)
        return value
    }

    /// 受け取った版を取り込む。以後の `tick()` は、これより大きな版になる。
    func observe(_ remote: String?) {
        guard let parsed = Self.parse(remote) else { return }
        let (changed, value, callback): (Bool, String, (@Sendable (String) -> Void)?) = lock.withLock {
            let before = (ms, counter)
            absorb(parsed.ms, parsed.counter)
            let changed = before != (ms, counter)
            return (changed, Self.format(ms, counter, _device), _onAdvance)
        }
        if changed { callback?(value) }
    }

    /// 呼ぶ側が lock を持っていること。
    private func absorb(_ rms: Int64, _ rc: Int) {
        if rms > ms || (rms == ms && rc > counter) {
            ms = rms
            counter = rc
        }
    }

    /// `"<ms>-<counter>-<device>"` を読む（読めなければ nil。`"0"` も nil）。
    static func parse(_ v: String?) -> (ms: Int64, counter: Int, device: String)? {
        guard let v else { return nil }
        let units = Array(v.utf16)
        guard units.count >= 19 else { return nil }
        let dash: UInt16 = 45
        guard let first = units.firstIndex(of: dash), first == 13 else { return nil }
        guard let second = units[(first + 1)...].firstIndex(of: dash), second == 18 else { return nil }
        let msText = String(decoding: units[0..<13], as: UTF16.self)
        let counterText = String(decoding: units[14..<18], as: UTF16.self)
        guard let ms = Int64(msText), let counter = Int(counterText) else { return nil }
        return (ms, counter, String(decoding: units[19...], as: UTF16.self))
    }

    /// 版の物理時刻（ミリ秒）。読めなければ 0。
    static func millisOf(_ v: String?) -> Int64 { parse(v)?.ms ?? 0 }
}
