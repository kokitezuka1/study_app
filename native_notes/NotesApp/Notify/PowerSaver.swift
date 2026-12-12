import UIKit

/// 電池を節約するべきときか（低電力モードで、しかも電源につながっていないとき）。今のアプリの PowerSaver。
///
/// 裏の重い処理（文字起こし・文字集め・前もって保存）と、通信の間隔を決めるために使う。書き味・描画には使わない。
/// 変わったら `didChange`（userInfo の "saving" に Bool）で知らせるので、止めていた処理はそこから再開する。
@MainActor
final class PowerSaver {
    static let shared = PowerSaver()
    static let didChange = Notification.Name("PrintNotePowerSaverDidChange")
    /// 前に調べた結果を使う間（秒）。
    static let cacheSeconds: TimeInterval = 20

    private let lowPower: @MainActor () -> Bool
    private let batteryState: @MainActor () -> UIDevice.BatteryState
    private let now: @MainActor () -> Date
    private(set) var saving = false
    private var checkedAt: Date?
    private var started = false

    init(
        lowPower: @escaping @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        batteryState: @escaping @MainActor () -> UIDevice.BatteryState = { UIDevice.current.batteryState },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.lowPower = lowPower
        self.batteryState = batteryState
        self.now = now
    }

    /// 低電力モードでも、電源につながっていれば節約しない（充電中にまとめてやる）。
    nonisolated static func shouldSave(lowPower: Bool, batteryState: UIDevice.BatteryState) -> Bool {
        lowPower && !(batteryState == .charging || batteryState == .full)
    }

    /// 見張りを始める（起動時に1回）。
    func start() {
        guard !started else { return }
        started = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        for name in [
            Notification.Name.NSProcessInfoPowerStateDidChange,
            UIDevice.batteryStateDidChangeNotification,
            UIApplication.didBecomeActiveNotification,
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in PowerSaver.shared.refresh() }
            }
        }
        refresh()
    }

    /// いま節約するべきか。短い間（20秒）は前に調べた結果を使う。
    func shouldDefer() -> Bool {
        if let checkedAt, now().timeIntervalSince(checkedAt) < Self.cacheSeconds { return saving }
        return refresh()
    }

    /// 調べ直す。変わったら知らせる。
    @discardableResult
    func refresh() -> Bool {
        let value = Self.shouldSave(lowPower: lowPower(), batteryState: batteryState())
        checkedAt = now()
        if value != saving {
            saving = value
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["saving": value])
        }
        return value
    }
}
