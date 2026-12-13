import Foundation
import Network

// 端末のネットの様子の見張り（NWPathMonitor）。家のサーバーにつながらないとき、
// 「モバイル回線なので届かない」のように言うためと、Wi-Fi に入ったら自動でつなぎ直すために使う。
// NWPathMonitor の知らせは自分のキューで届くので、様子は鍵をかけて持ち、変わったら main で知らせる。
// VPN の見分けは推測（つなぎ口の名前が utun など）。家の中だけを通す WireGuard は見えないことがある。

extension Notification.Name {
    /// 端末のネットの様子が変わった（main で届く。object は無し）。
    static let homeNetworkSituationDidChange = Notification.Name("HomeNetworkSituationDidChange")
}

/// 端末のネットの様子（アプリで1つ）。
final class HomeNetworkMonitor: @unchecked Sendable {
    static let shared = HomeNetworkMonitor()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var current: HomeNetworkSituation = .unknown

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.update(HomeNetworkMonitor.situation(of: path))
        }
        monitor.start(queue: DispatchQueue(label: "notes.homeServer.network", qos: .utility))
    }

    deinit { monitor.cancel() }

    /// 見張りを始める（起動のときに呼ぶ。初めて使うときにも始まる）。
    static func start() { _ = shared }

    /// 今の様子（まだ分からなければ .unknown）。
    var situation: HomeNetworkSituation { lock.withLock { current } }

    private func update(_ value: HomeNetworkSituation) {
        let changed: Bool = lock.withLock {
            let old = current
            current = value
            return old != value
        }
        guard changed else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .homeNetworkSituationDidChange, object: nil)
        }
    }

    /// NWPath から様子を作る。
    static func situation(of path: NWPath) -> HomeNetworkSituation {
        HomeNetworkSituation.from(
            satisfied: path.status == .satisfied,
            wifi: path.usesInterfaceType(.wifi),
            wired: path.usesInterfaceType(.wiredEthernet),
            cellular: path.usesInterfaceType(.cellular),
            interfaceNames: path.availableInterfaces.map(\.name)
        )
    }
}
