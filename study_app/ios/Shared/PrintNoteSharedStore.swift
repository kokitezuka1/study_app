import Foundation

enum PrintNoteIntegration {
  static let appGroupIdentifier = "group.com.kokitezuka.printnote"
  static let urlScheme = "printnote"
  static let methodChannelName = "study_app/ios_integration"
  static let widgetKind = "PrintNoteWidget"
  static let scanControlKind = "PrintNoteScanControl"
}

enum PrintNoteSharedStoreError: LocalizedError {
  case appGroupUnavailable
  case emptyPayload
  case unsupportedPayload
  case invalidIdentifier
  case invalidQuickAction

  var errorDescription: String? {
    switch self {
    case .appGroupUnavailable:
      return "共有領域を開けませんでした。App Group の設定を確認してください。"
    case .emptyPayload:
      return "内容が空のファイルは追加できません。"
    case .unsupportedPayload:
      return "この形式のデータは追加できません。"
    case .invalidIdentifier:
      return "共有データの識別子が正しくありません。"
    case .invalidQuickAction:
      return "クイックアクションが正しくありません。"
    }
  }
}

enum PrintNoteSharedItemType: String, Codable {
  case image
  case pdf
  case url
  case text
  case file
}

struct PrintNoteSharedItem: Codable, Equatable {
  let id: String
  let batchId: String
  let inputIndex: Int
  let type: PrintNoteSharedItemType
  let path: String?
  let url: String?
  let name: String?
  let mimeType: String?
  let destinationDocumentId: String?
  let destinationTitle: String?
  let createdAt: Date

  var flutterDictionary: [String: Any] {
    var value: [String: Any] = [
      "id": id,
      "batchId": batchId,
      "type": type.rawValue,
    ]
    if let path { value["path"] = path }
    if let url { value["url"] = url }
    if let name { value["name"] = name }
    if let mimeType { value["mimeType"] = mimeType }
    if let destinationDocumentId {
      value["destinationDocumentId"] = destinationDocumentId
    }
    if let destinationTitle { value["destinationTitle"] = destinationTitle }
    return value
  }
}

struct PrintNoteRecentNoteSnapshot: Codable, Equatable, Identifiable {
  let id: String
  let title: String
  let subject: String
}

/// 学習マネージャーの「次にやること」(ウィジェットに出す)。
struct PrintNoteAgendaSnapshot: Codable, Equatable {
  let slot: String
  let subject: String
  let task: String
  let time: String
  let done: Int
  let total: Int
}

/// 目標の日(日数はウィジェットが日付から数える)。
struct PrintNoteGoalSnapshot: Codable, Equatable {
  let title: String
  /// yyyy-MM-dd
  let date: String

  /// 今日から数えて、あと何日か(当日は 0、過ぎていれば負、日付が読めなければ nil)。
  func daysLeft(from now: Date = Date()) -> Int? {
    let parts = date.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    guard let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    else { return nil }
    return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: day).day
  }
}

struct PrintNoteSubjectMinutes: Codable, Equatable {
  let name: String
  let minutes: Int
}

/// 今日の勉強時間(すべての端末の合計)。
struct PrintNoteStudySnapshot: Codable, Equatable {
  /// yyyy-MM-dd(この日の値。日付が変わっていたら 0 として出す)
  let date: String
  let minutes: Int
  /// 直近7日の分(古い順、最後が date の日)
  let week: [Int]
  let subjects: [PrintNoteSubjectMinutes]
  /// 進んでいるタイマーが 0 から始まったとみなせる時刻
  var timerBase: Date? = nil
  /// 止めているタイマーの分
  var timerMinutes: Int? = nil
  var timerSubject: String? = nil

  static func dayKey(_ date: Date) -> String {
    let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  /// [now] の日の分(日付が変わっていれば 0)。
  func minutes(on now: Date) -> Int { date == Self.dayKey(now) ? minutes : 0 }
}

struct PrintNoteWidgetSnapshot: Codable, Equatable {
  static let currentVersion = 1

  let version: Int
  let totalNotes: Int
  let totalPages: Int
  let dueReviews: Int
  let streakDays: Int
  let lastNoteId: String?
  let lastNoteTitle: String?
  let updatedAt: String
  let recentNotes: [PrintNoteRecentNoteSnapshot]
  var agenda: PrintNoteAgendaSnapshot? = nil
  var goal: PrintNoteGoalSnapshot? = nil
  var study: PrintNoteStudySnapshot? = nil

  static var generic: PrintNoteWidgetSnapshot {
    PrintNoteWidgetSnapshot(
      version: currentVersion,
      totalNotes: 0,
      totalPages: 0,
      dueReviews: 0,
      streakDays: 0,
      lastNoteId: nil,
      lastNoteTitle: nil,
      updatedAt: ISO8601DateFormatter().string(from: Date()),
      recentNotes: []
    )
  }
}

enum PrintNoteQuickAction: String, Codable, CaseIterable {
  case scan
  case blank
  case lastNote
  case agenda
  case studyTime
  case addStudy
  case goals
  case morningAudio
}

/// Runner、Share Extension、WidgetKit が共有するファイルベースの受信箱。
/// payload のコピー完了後にだけ manifest を作るため、途中のファイルを
/// Runner が読み込むことはない。
final class PrintNoteSharedStore {
  private struct PendingQuickAction: Codable {
    let version: Int
    let action: PrintNoteQuickAction
    let createdAt: Date
  }

  private let fileManager: FileManager
  private let rootURL: URL
  private let payloadsURL: URL
  private let manifestsURL: URL
  private let widgetSnapshotURL: URL
  private let quickActionURL: URL
  private let lock = NSLock()
  private let encoder: JSONEncoder
  private let decoder: JSONDecoder

  /// `baseURL` はテスト専用の注入点。通常は App Group の container を使う。
  init(baseURL: URL? = nil, fileManager: FileManager = .default) throws {
    self.fileManager = fileManager
    let containerURL: URL
    if let baseURL {
      containerURL = baseURL
    } else if let appGroupURL = fileManager.containerURL(
      forSecurityApplicationGroupIdentifier: PrintNoteIntegration.appGroupIdentifier
    ) {
      containerURL = appGroupURL
    } else {
      throw PrintNoteSharedStoreError.appGroupUnavailable
    }

    rootURL = containerURL.appendingPathComponent(
      "PrintNoteIntegration",
      isDirectory: true
    )
    payloadsURL = rootURL.appendingPathComponent("Payloads", isDirectory: true)
    manifestsURL = rootURL.appendingPathComponent("Manifests", isDirectory: true)
    widgetSnapshotURL = rootURL.appendingPathComponent("widget-snapshot.json")
    quickActionURL = rootURL.appendingPathComponent("pending-quick-action.json")

    encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    decoder = JSONDecoder()

    try fileManager.createDirectory(
      at: payloadsURL,
      withIntermediateDirectories: true
    )
    try fileManager.createDirectory(
      at: manifestsURL,
      withIntermediateDirectories: true
    )
  }

  func stageFile(
    at sourceURL: URL,
    batchId: String,
    inputIndex: Int,
    type: PrintNoteSharedItemType,
    name: String? = nil,
    mimeType: String? = nil,
    destinationDocumentId: String? = nil,
    destinationTitle: String? = nil
  ) throws -> PrintNoteSharedItem {
    try lock.withLock {
      guard UUID(uuidString: batchId) != nil else {
        throw PrintNoteSharedStoreError.invalidIdentifier
      }

      let didAccess = sourceURL.startAccessingSecurityScopedResource()
      defer {
        if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
      }

      let values = try sourceURL.resourceValues(forKeys: [
        .isRegularFileKey,
        .fileSizeKey,
      ])
      guard values.isRegularFile == true else {
        throw PrintNoteSharedStoreError.unsupportedPayload
      }
      guard (values.fileSize ?? 0) > 0 else {
        throw PrintNoteSharedStoreError.emptyPayload
      }

      let id = UUID().uuidString
      let preferredName = normalizedFileName(
        name ?? sourceURL.lastPathComponent,
        fallbackExtension: sourceURL.pathExtension
      )
      let destinationURL = payloadsURL.appendingPathComponent(
        "\(id)-\(preferredName)",
        isDirectory: false
      )
      let temporaryURL = payloadsURL.appendingPathComponent(
        ".\(id).partial",
        isDirectory: false
      )

      do {
        try? fileManager.removeItem(at: temporaryURL)
        try fileManager.copyItem(at: sourceURL, to: temporaryURL)
        let copiedSize = try temporaryURL.resourceValues(
          forKeys: [.fileSizeKey]
        ).fileSize ?? 0
        guard copiedSize > 0 else {
          throw PrintNoteSharedStoreError.emptyPayload
        }
        try fileManager.moveItem(at: temporaryURL, to: destinationURL)

        let item = PrintNoteSharedItem(
          id: id,
          batchId: batchId,
          inputIndex: max(inputIndex, 0),
          type: type,
          path: destinationURL.path,
          url: nil,
          name: preferredName,
          mimeType: normalizedOptional(mimeType),
          destinationDocumentId: normalizedOptional(destinationDocumentId),
          destinationTitle: normalizedOptional(destinationTitle),
          createdAt: Date()
        )
        try writeManifest(item)
        return item
      } catch {
        try? fileManager.removeItem(at: temporaryURL)
        try? fileManager.removeItem(at: destinationURL)
        throw error
      }
    }
  }

  func stageData(
    _ data: Data,
    batchId: String,
    inputIndex: Int,
    type: PrintNoteSharedItemType,
    name: String,
    mimeType: String? = nil,
    destinationDocumentId: String? = nil,
    destinationTitle: String? = nil
  ) throws -> PrintNoteSharedItem {
    try lock.withLock {
      guard UUID(uuidString: batchId) != nil else {
        throw PrintNoteSharedStoreError.invalidIdentifier
      }
      guard !data.isEmpty else { throw PrintNoteSharedStoreError.emptyPayload }
      guard type != .url else {
        throw PrintNoteSharedStoreError.unsupportedPayload
      }

      let id = UUID().uuidString
      let preferredName = normalizedFileName(name, fallbackExtension: nil)
      let destinationURL = payloadsURL.appendingPathComponent(
        "\(id)-\(preferredName)",
        isDirectory: false
      )
      do {
        try data.write(to: destinationURL, options: [.atomic])
        let item = PrintNoteSharedItem(
          id: id,
          batchId: batchId,
          inputIndex: max(inputIndex, 0),
          type: type,
          path: destinationURL.path,
          url: nil,
          name: preferredName,
          mimeType: normalizedOptional(mimeType),
          destinationDocumentId: normalizedOptional(destinationDocumentId),
          destinationTitle: normalizedOptional(destinationTitle),
          createdAt: Date()
        )
        try writeManifest(item)
        return item
      } catch {
        try? fileManager.removeItem(at: destinationURL)
        throw error
      }
    }
  }

  func stageURL(
    _ sharedURL: URL,
    batchId: String,
    inputIndex: Int,
    name: String? = nil,
    destinationDocumentId: String? = nil,
    destinationTitle: String? = nil
  ) throws -> PrintNoteSharedItem {
    try lock.withLock {
      guard UUID(uuidString: batchId) != nil else {
        throw PrintNoteSharedStoreError.invalidIdentifier
      }
      guard
        !sharedURL.isFileURL,
        let scheme = sharedURL.scheme?.lowercased(),
        ["http", "https"].contains(scheme),
        sharedURL.host != nil
      else {
        throw PrintNoteSharedStoreError.unsupportedPayload
      }

      let item = PrintNoteSharedItem(
        id: UUID().uuidString,
        batchId: batchId,
        inputIndex: max(inputIndex, 0),
        type: .url,
        path: nil,
        url: sharedURL.absoluteString,
        name: normalizedOptional(name) ?? sharedURL.host,
        mimeType: "text/uri-list",
        destinationDocumentId: normalizedOptional(destinationDocumentId),
        destinationTitle: normalizedOptional(destinationTitle),
        createdAt: Date()
      )
      try writeManifest(item)
      return item
    }
  }

  func pendingItems() throws -> [PrintNoteSharedItem] {
    try lock.withLock {
      let manifestURLs = try fileManager.contentsOfDirectory(
        at: manifestsURL,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
      let items = manifestURLs.compactMap { manifestURL -> PrintNoteSharedItem? in
        guard
          manifestURL.pathExtension == "json",
          let data = try? Data(contentsOf: manifestURL),
          let item = try? decoder.decode(PrintNoteSharedItem.self, from: data),
          isReadable(item)
        else { return nil }
        return item
      }
      return items.sorted { left, right in
        if left.batchId == right.batchId {
          if left.inputIndex != right.inputIndex {
            return left.inputIndex < right.inputIndex
          }
          return left.createdAt < right.createdAt
        }
        return left.createdAt < right.createdAt
      }
    }
  }

  /// 既に削除済みの ID は成功扱いにする。
  func complete(ids: [String]) throws {
    lock.withLock {
      for id in Set(ids) {
        guard UUID(uuidString: id) != nil else { continue }
        let manifestURL = manifestURL(for: id)
        if
          let data = try? Data(contentsOf: manifestURL),
          let item = try? decoder.decode(PrintNoteSharedItem.self, from: data),
          let path = item.path
        {
          let payloadURL = URL(fileURLWithPath: path).standardizedFileURL
          if isInsidePayloadDirectory(payloadURL) {
            try? fileManager.removeItem(at: payloadURL)
          }
        }
        try? fileManager.removeItem(at: manifestURL)
      }
    }
  }

  func cleanup(batchId: String) throws {
    try lock.withLock {
      guard UUID(uuidString: batchId) != nil else { return }
      let manifestURLs = try fileManager.contentsOfDirectory(
        at: manifestsURL,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
      for manifestURL in manifestURLs {
        guard
          let data = try? Data(contentsOf: manifestURL),
          let item = try? decoder.decode(PrintNoteSharedItem.self, from: data),
          item.batchId == batchId
        else { continue }
        if let path = item.path {
          let payloadURL = URL(fileURLWithPath: path).standardizedFileURL
          if isInsidePayloadDirectory(payloadURL) {
            try? fileManager.removeItem(at: payloadURL)
          }
        }
        try? fileManager.removeItem(at: manifestURL)
      }
    }
  }

  func updateWidgetSnapshot(arguments: [String: Any]) throws {
    try lock.withLock {
      let recentNotes = (arguments["recentNotes"] as? [[String: Any]] ?? [])
        .prefix(8)
        .compactMap { value -> PrintNoteRecentNoteSnapshot? in
          guard let id = normalizedOptional(value["id"] as? String) else {
            return nil
          }
          return PrintNoteRecentNoteSnapshot(
            id: id,
            title: normalizedOptional(value["title"] as? String) ?? "名称未設定",
            subject: normalizedOptional(value["subject"] as? String) ?? ""
          )
        }
      let snapshot = PrintNoteWidgetSnapshot(
        version: PrintNoteWidgetSnapshot.currentVersion,
        totalNotes: nonnegativeInteger(arguments["totalNotes"]),
        totalPages: nonnegativeInteger(arguments["totalPages"]),
        dueReviews: nonnegativeInteger(arguments["dueReviews"]),
        streakDays: nonnegativeInteger(arguments["streakDays"]),
        lastNoteId: normalizedOptional(arguments["lastNoteId"] as? String),
        lastNoteTitle: normalizedOptional(arguments["lastNoteTitle"] as? String),
        updatedAt: normalizedOptional(arguments["updatedAt"] as? String)
          ?? ISO8601DateFormatter().string(from: Date()),
        recentNotes: recentNotes,
        agenda: (arguments["agenda"] as? [String: Any]).flatMap { value in
          guard let total = value["total"] as? Int, total > 0 else { return nil }
          return PrintNoteAgendaSnapshot(
            slot: normalizedOptional(value["slot"] as? String) ?? "",
            subject: normalizedOptional(value["subject"] as? String) ?? "",
            task: normalizedOptional(value["task"] as? String) ?? "",
            time: normalizedOptional(value["time"] as? String) ?? "",
            done: nonnegativeInteger(value["done"]),
            total: total
          )
        },
        goal: (arguments["goal"] as? [String: Any]).flatMap { value in
          guard
            let title = normalizedOptional(value["title"] as? String),
            let date = normalizedOptional(value["date"] as? String)
          else { return nil }
          return PrintNoteGoalSnapshot(title: title, date: date)
        },
        study: (arguments["study"] as? [String: Any]).flatMap { value in
          guard let date = normalizedOptional(value["date"] as? String) else { return nil }
          let subjects = (value["subjects"] as? [[String: Any]] ?? []).prefix(3).compactMap {
            item -> PrintNoteSubjectMinutes? in
            guard let name = normalizedOptional(item["name"] as? String) else { return nil }
            return PrintNoteSubjectMinutes(name: name, minutes: nonnegativeInteger(item["minutes"]))
          }
          return PrintNoteStudySnapshot(
            date: date,
            minutes: nonnegativeInteger(value["minutes"]),
            week: (value["week"] as? [Any] ?? []).prefix(7).map { nonnegativeInteger($0) },
            subjects: subjects,
            timerBase: (value["timerBase"] as? String).flatMap {
              let f = ISO8601DateFormatter()
              f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
              return f.date(from: $0) ?? ISO8601DateFormatter().date(from: $0)
            },
            timerMinutes: value["timerMinutes"] as? Int,
            timerSubject: normalizedOptional(value["timerSubject"] as? String)
          )
        }
      )
      let data = try encoder.encode(snapshot)
      try data.write(to: widgetSnapshotURL, options: [.atomic])
    }
  }

  /// 欠損・破損・将来バージョンは private data を一切含まない汎用表示に戻す。
  func widgetSnapshot() -> PrintNoteWidgetSnapshot {
    lock.withLock {
      guard
        let data = try? Data(contentsOf: widgetSnapshotURL),
        let snapshot = try? decoder.decode(PrintNoteWidgetSnapshot.self, from: data),
        snapshot.version == PrintNoteWidgetSnapshot.currentVersion
      else { return .generic }
      return snapshot
    }
  }

  func setPendingQuickAction(_ action: PrintNoteQuickAction) throws {
    try lock.withLock {
      let pending = PendingQuickAction(version: 1, action: action, createdAt: Date())
      let data = try encoder.encode(pending)
      try data.write(to: quickActionURL, options: [.atomic])
    }
  }

  /// 読み取りに成功した時だけ削除する。破損データは再実行せず破棄する。
  func takePendingQuickAction() -> PrintNoteQuickAction? {
    lock.withLock {
      guard let data = try? Data(contentsOf: quickActionURL) else { return nil }
      guard
        let pending = try? decoder.decode(PendingQuickAction.self, from: data),
        pending.version == 1
      else {
        try? fileManager.removeItem(at: quickActionURL)
        return nil
      }
      try? fileManager.removeItem(at: quickActionURL)
      return pending.action
    }
  }

  private func writeManifest(_ item: PrintNoteSharedItem) throws {
    let data = try encoder.encode(item)
    try data.write(to: manifestURL(for: item.id), options: [.atomic])
  }

  private func manifestURL(for id: String) -> URL {
    manifestsURL.appendingPathComponent("\(id).json", isDirectory: false)
  }

  private func isReadable(_ item: PrintNoteSharedItem) -> Bool {
    if item.type == .url {
      guard
        let rawURL = item.url,
        let url = URL(string: rawURL),
        let scheme = url.scheme?.lowercased(),
        ["http", "https"].contains(scheme)
      else { return false }
      return true
    }
    guard let path = item.path else { return false }
    let url = URL(fileURLWithPath: path).standardizedFileURL
    guard isInsidePayloadDirectory(url) else { return false }
    let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    return (size ?? 0) > 0
  }

  private func isInsidePayloadDirectory(_ url: URL) -> Bool {
    let directoryPath = payloadsURL.standardizedFileURL.path + "/"
    return url.path.hasPrefix(directoryPath)
  }

  private func normalizedFileName(
    _ rawValue: String,
    fallbackExtension: String?
  ) -> String {
    var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
    value = value.components(separatedBy: invalid).joined(separator: "-")
    value = String(value.prefix(100))
    if value.isEmpty { value = "shared-item" }
    if
      URL(fileURLWithPath: value).pathExtension.isEmpty,
      let fallbackExtension = normalizedOptional(fallbackExtension)
    {
      value += ".\(fallbackExtension)"
    }
    return value
  }

  private func normalizedOptional(_ rawValue: String?) -> String? {
    guard let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty else { return nil }
    return value
  }

  private func nonnegativeInteger(_ value: Any?) -> Int {
    if let number = value as? NSNumber { return max(number.intValue, 0) }
    if let integer = value as? Int { return max(integer, 0) }
    return 0
  }
}

private extension NSLock {
  func withLock<T>(_ operation: () throws -> T) rethrows -> T {
    lock()
    defer { unlock() }
    return try operation()
  }
}
