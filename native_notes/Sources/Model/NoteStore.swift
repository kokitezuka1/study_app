import Foundation

/// ノートの保存先: Documents/notes/<id>.json。
/// 書き込みは裏のキューで行い、画面の処理を止めない。読み込みも同じキューを通すので、
/// 書きかけのファイルを読むことはない。
@MainActor
final class NoteStore {
  let directory: URL
  private let ioQueue = DispatchQueue(label: "com.kokitezuka.printnote.notes.io", qos: .utility)
  private var saveTasks: [String: Task<Void, Never>] = [:]

  /// 書き終わってから保存するまでの待ち時間。
  static let saveDelay: Duration = .milliseconds(500)

  init(directory: URL) {
    self.directory = directory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  /// アプリの Documents/notes。
  nonisolated static func defaultDirectoryURL(folderName: String = "notes") -> URL {
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    return docs.appendingPathComponent(folderName, isDirectory: true)
  }

  func fileURL(for id: String) -> URL {
    directory.appendingPathComponent("\(id).json")
  }

  // MARK: - 読む

  /// 一覧(新しく更新した順)。
  func loadSummaries() -> [NoteSummary] {
    let dir = directory
    let list: [NoteSummary] = ioQueue.sync {
      let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
      let decoder = JSONDecoder()
      return files.filter { $0.pathExtension == "json" }.compactMap { url in
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(NoteSummary.self, from: data)
      }
    }
    return list.sorted { a, b in
      (StudyDocument.parseDate(a.updated) ?? .distantPast) > (StudyDocument.parseDate(b.updated) ?? .distantPast)
    }
  }

  func load(id: String) -> StudyDocument? {
    let url = fileURL(for: id)
    return ioQueue.sync {
      guard let data = try? Data(contentsOf: url) else { return nil }
      return try? JSONDecoder().decode(StudyDocument.self, from: data)
    }
  }

  // MARK: - 書く

  /// 0.5秒後にまとめて保存する。その間にまた呼ばれたら、最後の中身だけを保存する。
  func scheduleSave(_ document: StudyDocument) {
    let id = document.id
    saveTasks[id]?.cancel()
    saveTasks[id] = Task { [weak self] in
      try? await Task.sleep(for: Self.saveDelay)
      guard !Task.isCancelled, let self else { return }
      self.saveTasks[id] = nil
      self.saveNow(document)
    }
  }

  /// 待たずに保存する(画面を閉じるとき・アプリが裏へ回るとき)。
  func saveNow(_ document: StudyDocument) {
    saveTasks[document.id]?.cancel()
    saveTasks[document.id] = nil
    let url = fileURL(for: document.id)
    ioQueue.async {
      Self.write(document, to: url)
    }
  }

  func delete(id: String) {
    saveTasks[id]?.cancel()
    saveTasks[id] = nil
    let url = fileURL(for: id)
    ioQueue.async {
      try? FileManager.default.removeItem(at: url)
    }
  }

  /// 裏のキューの仕事が全部終わるまで待つ(テスト用)。
  func waitForPendingWrites() {
    ioQueue.sync {}
  }

  nonisolated private static func write(_ document: StudyDocument, to url: URL) {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(document)
      try data.write(to: url, options: .atomic)
    } catch {
      NSLog("ノートを保存できませんでした: \(error)")
    }
  }
}
