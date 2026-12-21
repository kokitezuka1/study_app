import UIKit

// 設定 › 容量の内訳。アプリがこの端末で使っている容量を、置き場所ごとに数えて見せる（12/21「アプリが10GBある」）。
// 数えるだけで、ノートには触らない。消せるのは、作り直せる一時ファイルとキャッシュだけ（確かめてから）。

struct StorageUsageEntry: Sendable, Equatable {
    var name: String
    var detail: String
    var bytes: Int64
    var url: URL
}

struct StorageUsageSection: Sendable {
    var title: String
    var footer: String
    var entries: [StorageUsageEntry]
    var total: Int64 { entries.reduce(0) { $0 + $1.bytes } }
}

enum StorageUsage {
    /// 置き場所の呼び名（コードの中のフォルダ名 → 画面の言葉）。
    static let names: [String: (String, String)] = [
        "notes": ("ノート", "ノートの中身（線・文字）"),
        "images": ("ページの画像", "背景の画像・貼った写真・同期で受け取ったページの画像"),
        "pdf": ("取り込んだPDF", "PDFのノートの元のファイル"),
        "history": ("ノートの履歴", "1日1回の自動保存と手動の保存（1冊20件まで）"),
        "cards": ("カード", "単語帳"),
        "library": ("本棚", "フォルダ・並び順"),
        "agenda": ("学習マネージャー", "予定・受講予定表"),
        "home-sync": ("同期の覚え書き", "前に受け取ったノートの写し（くらべるため）"),
        "basis": ("同期の写し", "ノートごとに前回の中身"),
        "Thumbnails": ("サムネイル", "一覧の小さな絵（作り直せる）"),
        "podcasts": ("Podcast", "ノートから作った音声"),
        "morning_audio": ("朝の学校連絡", "音声（7日分）"),
        "secretary": ("秘書", "会話の記録"),
        "Agent": ("エージェント", "会話の記録"),
        "Recordings": ("録音", "授業の録音"),
        "recordings": ("録音", "授業の録音"),
    ]

    nonisolated static func label(_ url: URL) -> (String, String) {
        names[url.lastPathComponent] ?? (url.lastPathComponent, "")
    }

    /// フォルダの中を全部たして、端末で使っている大きさ（バイト）。
    nonisolated static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let v = try? url.resourceValues(forKeys: Set(keys))
            return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return total
    }

    nonisolated static func children(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    /// 1つの置き場所の中を、中のフォルダごとに数える（`expand` の名前のフォルダは、もう1段中まで分ける）。
    nonisolated static func section(title: String, footer: String, root: URL?, expand: Set<String> = []) -> StorageUsageSection? {
        guard let root else { return nil }
        var entries: [StorageUsageEntry] = []
        for child in children(root) {
            if expand.contains(child.lastPathComponent) {
                var rest = size(of: child)
                for inner in children(child) {
                    let bytes = size(of: inner)
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: inner.path, isDirectory: &isDir)
                    guard isDir.boolValue else { continue }
                    rest -= bytes
                    let (name, detail) = label(inner)
                    entries.append(StorageUsageEntry(name: name, detail: detail, bytes: bytes, url: inner))
                }
                let (name, detail) = label(child)
                entries.append(StorageUsageEntry(name: name, detail: detail, bytes: max(0, rest), url: child))
            } else {
                let (name, detail) = label(child)
                entries.append(StorageUsageEntry(name: name, detail: detail, bytes: size(of: child), url: child))
            }
        }
        entries.removeAll { $0.bytes < 1_000_000 }
        entries.sort { $0.bytes > $1.bytes }
        return StorageUsageSection(title: title, footer: footer, entries: entries)
    }

    nonisolated static func measure() -> [StorageUsageSection] {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        let tmp = fm.temporaryDirectory
        var sections: [StorageUsageSection] = []
        if let s = section(title: "書類", footer: "ノートと、その画像・PDF・履歴です。", root: documents, expand: ["notes"]) { sections.append(s) }
        if let s = section(title: "アプリのデータ", footer: "同期のための覚え書きなどです。", root: support, expand: ["home-sync"]) { sections.append(s) }
        if let s = section(title: "キャッシュ", footer: "作り直せるものです。", root: caches) { sections.append(s) }
        let tmpBytes = size(of: tmp)
        if tmpBytes >= 1_000_000 {
            sections.append(StorageUsageSection(title: "一時ファイル", footer: "書き出し・読み込みの途中の物です。作り直せます。",
                                                entries: [StorageUsageEntry(name: "一時ファイル", detail: "書き出し・取り込みの途中",
                                                                            bytes: tmpBytes, url: tmp)]))
        }
        return sections
    }

    /// 作り直せる物（一時ファイルとキャッシュ）だけを消す。ノート・画像・PDF・履歴には触らない。
    nonisolated static func clearRebuildable() {
        let fm = FileManager.default
        var roots = [fm.temporaryDirectory]
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first { roots.append(caches) }
        for root in roots {
            for child in children(root) { try? fm.removeItem(at: child) }
        }
    }

    nonisolated static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

@MainActor
final class StorageUsageViewController: UITableViewController {
    private var sections: [StorageUsageSection] = []
    private var measuring = true

    init() { super.init(style: .insetGrouped) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "容量の内訳"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.rightBarButtonItem = UIBarButtonItem(primaryAction: UIAction(title: "キャッシュを消す") { [weak self] _ in
            self?.confirmClear()
        })
        reload()
    }

    private func reload() {
        measuring = true
        tableView.reloadData()
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { StorageUsage.measure() }.value
            guard let self else { return }
            self.sections = result
            self.measuring = false
            let total = result.reduce(Int64(0)) { $0 + $1.total }
            self.navigationItem.prompt = "合計 \(StorageUsage.text(total))（1MB未満は省く）"
            self.tableView.reloadData()
        }
    }

    private func confirmClear() {
        let alert = UIAlertController(title: "キャッシュと一時ファイルを消しますか？",
                                      message: "サムネイルと、書き出し・取り込みの途中の物だけを消します。ノート・画像・PDF・履歴は消しません。サムネイルは開いた時に作り直します。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: "消す", style: .destructive) { [weak self] _ in
            Task { [weak self] in
                await Task.detached(priority: .userInitiated) { StorageUsage.clearRebuildable() }.value
                self?.reload()
            }
        })
        present(alert, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { measuring ? 1 : sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        measuring ? 1 : sections[section].entries.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !measuring else { return nil }
        let s = sections[section]
        return "\(s.title)  \(StorageUsage.text(s.total))"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        measuring ? nil : sections[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        var content = UIListContentConfiguration.valueCell()
        if measuring {
            content.text = "数えています…"
        } else {
            let e = sections[indexPath.section].entries[indexPath.row]
            content = UIListContentConfiguration.subtitleCell()
            content.text = "\(e.name)　\(StorageUsage.text(e.bytes))"
            content.secondaryText = e.detail.isEmpty ? nil : e.detail
            content.secondaryTextProperties.color = .secondaryLabel
        }
        cell.contentConfiguration = content
        return cell
    }
}
