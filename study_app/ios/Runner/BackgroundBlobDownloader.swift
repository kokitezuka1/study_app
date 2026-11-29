import Flutter
import Foundation
import Security
import UIKit

/// ノートの画像を、iOS のバックグラウンドのダウンロード(URLSession background)で取ってくる。
///
/// アプリを閉じても・裏に回しても、iOS が Wi-Fi のときに取り続ける(モバイル通信・
/// インターネット共有・低データモードでは取らない)。取れたファイルは
/// Documents/study_app/images/<name> に置く(Dart の ImageFiles と同じ置き場)。
/// 何を取るかは Dart が決めて `enqueue` で渡す。取れなかったものは捨てて、次に
/// アプリが前もって保存を始めたときに Dart がもう一度渡す。
final class BackgroundBlobDownloader: NSObject, URLSessionDownloadDelegate {
  static let shared = BackgroundBlobDownloader()
  static let sessionIdentifier = "com.kokitezuka.printnote.blob-downloads"

  /// 一度に iOS へ頼んでおく数。アプリが裏で止まっていても iOS が取り続けられるよう、
  /// 多めに渡す(取り終えて起こされたら、残りを足す)。
  private let maxActive = 1500

  /// handleEventsForBackgroundURLSession で受け取った、終わったら呼ぶもの。
  var backgroundCompletion: (() -> Void)?

  private let delegateQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.name = "printnote.blob-downloads"
    return queue
  }()

  private var session: URLSession?
  // 以下は delegateQueue の上でだけ触る。
  private var pending: [Item] = []
  private var pendingKeys = Set<String>()
  private var activeKeys = Set<String>()
  private var headers: [String: String] = [:]
  private var anchors: [SecCertificate] = []
  private var anchorPems: [String] = []
  private var completedSinceSave = 0
  private var finished = 0
  private var failed = 0
  private var loaded = false

  struct Item: Codable {
    let key: String
    let url: String
    let name: String
  }

  private struct State: Codable {
    var pending: [Item]
    var headers: [String: String]
    var anchors: [String]
  }

  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// アプリを裏に回したあと、少しのあいだ(25秒)動かしておく。開いてすぐ閉じても、
  /// Dart がまだ渡していない画像を iOS に渡し終えられるように。
  @objc private func didEnterBackground() {
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "printnote.prefetch") {
      [weak self] in self?.endBackgroundTask()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
      self?.endBackgroundTask()
    }
  }

  @objc private func willEnterForeground() { endBackgroundTask() }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  /// セッションをつなぎ直す(起動時・裏で起こされたとき)。何度呼んでもよい。
  func start() {
    if session != nil { return }
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(didEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    center.addObserver(
      self, selector: #selector(willEnterForeground),
      name: UIApplication.willEnterForegroundNotification, object: nil)
    let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
    config.allowsCellularAccess = false
    config.allowsExpensiveNetworkAccess = false
    config.allowsConstrainedNetworkAccess = false
    config.sessionSendsLaunchEvents = true
    config.isDiscretionary = false
    config.httpMaximumConnectionsPerHost = 4
    config.timeoutIntervalForResource = 3 * 24 * 60 * 60
    session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    delegateQueue.addOperation { [weak self] in
      self?.loadIfNeeded()
    }
    session?.getAllTasks { [weak self] tasks in
      self?.delegateQueue.addOperation {
        guard let self else { return }
        for task in tasks where task.state == .running || task.state == .suspended {
          if let key = Self.parse(task.taskDescription)?.key { self.activeKeys.insert(key) }
        }
        self.refill()
      }
    }
  }

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "study_app/blob_downloads", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      self.start()
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "enqueue":
        let items = (args["items"] as? [[String: Any]] ?? []).compactMap { raw -> Item? in
          guard let key = raw["key"] as? String, let url = raw["url"] as? String,
            let name = raw["name"] as? String, !key.isEmpty, !name.isEmpty,
            !name.contains("/"), name != "..", URL(string: url) != nil
          else { return nil }
          return Item(key: key, url: url, name: name)
        }
        let headers = args["headers"] as? [String: String] ?? [:]
        let pems = args["anchors"] as? [String] ?? []
        self.delegateQueue.addOperation {
          let added = self.enqueue(items, headers: headers, pems: pems)
          DispatchQueue.main.async { result(added) }
        }
      case "queuedKeys":
        self.delegateQueue.addOperation {
          let keys = Array(self.pendingKeys.union(self.activeKeys))
          DispatchQueue.main.async { result(keys) }
        }
      case "status":
        self.delegateQueue.addOperation {
          let status: [String: Any] = [
            "pending": self.pending.count,
            "active": self.activeKeys.count,
            "finished": self.finished,
            "failed": self.failed,
          ]
          DispatchQueue.main.async { result(status) }
        }
      case "cancelAll":
        self.delegateQueue.addOperation {
          self.pending.removeAll()
          self.pendingKeys.removeAll()
          self.save()
          self.session?.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
          }
          DispatchQueue.main.async { result(nil) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - 待ち行列(delegateQueue の上)

  private func enqueue(_ items: [Item], headers: [String: String], pems: [String]) -> Int {
    loadIfNeeded()
    if !headers.isEmpty { self.headers = headers }
    if !pems.isEmpty {
      anchorPems = pems
      anchors = pems.compactMap(Self.certificate(fromPem:))
    }
    var added = 0
    for item in items where !pendingKeys.contains(item.key) && !activeKeys.contains(item.key) {
      pending.append(item)
      pendingKeys.insert(item.key)
      added += 1
    }
    save()
    refill()
    return added
  }

  private func refill() {
    guard let session else { return }
    while activeKeys.count < maxActive, !pending.isEmpty {
      let item = pending.removeFirst()
      pendingKeys.remove(item.key)
      guard let url = URL(string: item.url) else { continue }
      if FileManager.default.fileExists(atPath: Self.imagesDirectory.appendingPathComponent(item.name).path) {
        continue
      }
      var request = URLRequest(url: url)
      headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
      let task = session.downloadTask(with: request)
      task.taskDescription = "\(item.key)\n\(item.name)"
      activeKeys.insert(item.key)
      task.resume()
    }
  }

  private func loadIfNeeded() {
    if loaded { return }
    loaded = true
    guard let data = try? Data(contentsOf: Self.stateFile),
      let state = try? JSONDecoder().decode(State.self, from: data)
    else { return }
    for item in state.pending where !pendingKeys.contains(item.key) {
      pending.append(item)
      pendingKeys.insert(item.key)
    }
    if headers.isEmpty { headers = state.headers }
    if anchorPems.isEmpty {
      anchorPems = state.anchors
      anchors = state.anchors.compactMap(Self.certificate(fromPem:))
    }
  }

  private func save() {
    completedSinceSave = 0
    let state = State(pending: pending, headers: headers, anchors: anchorPems)
    do {
      let dir = Self.stateFile.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(state)
      try data.write(to: Self.stateFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      NSLog("BackgroundBlobDownloader: save failed: \(error)")
    }
  }

  private func taskEnded(_ task: URLSessionTask) {
    if let key = Self.parse(task.taskDescription)?.key { activeKeys.remove(key) }
    completedSinceSave += 1
    if completedSinceSave >= 30 || pending.isEmpty { save() }
    refill()
  }

  // MARK: - URLSessionDownloadDelegate

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
  ) {
    guard let (_, name) = Self.parse(downloadTask.taskDescription) else { return }
    guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else {
      failed += 1
      return
    }
    let fm = FileManager.default
    let dir = Self.imagesDirectory
    let target = dir.appendingPathComponent(name)
    let tmp = dir.appendingPathComponent("\(name).bg.tmp")
    do {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      try? fm.removeItem(at: tmp)
      try fm.moveItem(at: location, to: tmp)
      if fm.fileExists(atPath: target.path) {
        try? fm.removeItem(at: tmp)
      } else {
        try fm.moveItem(at: tmp, to: target)
      }
      finished += 1
    } catch {
      try? fm.removeItem(at: tmp)
      failed += 1
      NSLog("BackgroundBlobDownloader: move failed: \(error)")
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let error = error as? URLError, error.code != .cancelled { failed += 1 }
    taskEnded(task)
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    delegateQueue.addOperation { [weak self] in self?.save() }
    DispatchQueue.main.async { [weak self] in
      self?.backgroundCompletion?()
      self?.backgroundCompletion = nil
    }
  }

  /// 家のサーバーは Caddy の内部の証明書なので、アプリに入っているルート証明書で確かめる。
  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    if !anchors.isEmpty {
      SecTrustSetAnchorCertificates(trust, anchors as CFArray)
      SecTrustSetAnchorCertificatesOnly(trust, false)
    }
    var error: CFError?
    if SecTrustEvaluateWithError(trust, &error) {
      completionHandler(.useCredential, URLCredential(trust: trust))
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  // MARK: - 補助

  private static func parse(_ description: String?) -> (key: String, name: String)? {
    guard let parts = description?.split(separator: "\n", maxSplits: 1), parts.count == 2 else {
      return nil
    }
    return (String(parts[0]), String(parts[1]))
  }

  private static var documents: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  static var imagesDirectory: URL {
    documents.appendingPathComponent("study_app/images", isDirectory: true)
  }

  private static var stateFile: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("blob-downloads.json")
  }

  private static func certificate(fromPem pem: String) -> SecCertificate? {
    let body = pem
      .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
      .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
      .components(separatedBy: .whitespacesAndNewlines).joined()
    guard let der = Data(base64Encoded: body) else { return nil }
    return SecCertificateCreateWithData(nil, der as CFData)
  }
}
