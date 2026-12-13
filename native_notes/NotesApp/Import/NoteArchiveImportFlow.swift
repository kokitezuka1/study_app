import UIKit
import UniformTypeIdentifiers

/// 元データの zip（今のアプリの「生データの書き出し」・このアプリの「元データ（zip）」）を取り込む流れ。
///
/// 入口: 一覧の「読み込む」で .zip を選ぶ・ファイルアプリの「このアプリで開く」/共有シート（onOpenURL）・
/// 一覧へのドラッグ＆ドロップ。どれもここに来る。
///
/// 1. zip を作業用のフォルダへ写し、中のノートを調べる（画面の上の帯で「zip を読んでいます」）。
/// 2. 同じノート（同じ id・前に同じ zip から取り込んだもの）が本棚にあれば、「新しく取り込む／同じノートを置き換える」を聞く。
///    置き換える時は、今の中身を履歴（「zip で置き換える前」）に残してから入れ替える。ロックしたノートは置き換えない。
/// 3. 1冊ずつ作って保存する（帯に「n / m冊」）。1冊が読めなくても、ほかは取り込む。
/// 4. 何冊・何ページ・取り込めなかったものを知らせる。1冊なら「開く」。
///
/// ノートの id: 本棚に無く、同期の版を持つ（このアプリの書き出し）なら zip の id のまま。今のアプリの zip は版を持たないので、
/// 新しい id にする（同期で同じ id の古い中身が新しい版として上書きしないように）。どちらも元の id は `importedFrom` に残す。
@MainActor
final class NoteArchiveImportFlow {
    /// 同じノートがあった時の選び方。
    enum ConflictChoice: Sendable {
        case newCopies
        case replace
        case cancel
    }

    /// 置き換える前の中身を残す、履歴の名前。
    static let historyLabel = "zip で置き換える前"

    /// 動いている流れ（終わるまで持っておく）。
    private static var running: [NoteArchiveImportFlow] = []

    private let library: LibraryController
    private weak var presenter: UIViewController?
    private let folder: String
    private let open: @MainActor (String) -> Void
    private var activity: ActivityItem?

    private var store: DocumentStore { library.store }

    private init(library: LibraryController, presenter: UIViewController, folder: String,
                 open: @escaping @MainActor (String) -> Void) {
        self.library = library
        self.presenter = presenter
        self.folder = folder
        self.open = open
    }

    /// zip を取り込む。folder は1冊だけの時に入れるフォルダ（"" なら zip のフォルダのまま）。
    /// removesSources なら、写した後に元のファイルを消す（ドロップで受け取った一時ファイル）。
    static func start(urls: [URL], library: LibraryController, presenter: UIViewController, folder: String,
                      removesSources: Bool = false, open: @escaping @MainActor (String) -> Void) {
        guard !urls.isEmpty else { return }
        let flow = NoteArchiveImportFlow(library: library, presenter: presenter, folder: folder, open: open)
        running.append(flow)
        Task { @MainActor in
            await flow.run(urls, removesSources: removesSources)
            running.removeAll { $0 === flow }
        }
    }

    // MARK: 流れ

    /// 写して調べた1つの zip。
    private struct Opened: Sendable {
        var name: String
        var source: RawNoteArchive.Source?
        var inspection: RawNoteArchive.Inspection?
        var error: (any Error)?
    }

    /// 1冊をどう取り込むか。
    private struct Planned: Sendable {
        var source: RawNoteArchive.Source
        var candidate: RawNoteArchive.Candidate
        var placement: RawNoteArchive.Placement
        var replaces: Bool
    }

    /// 作った結果。
    private struct Built: Sendable {
        var planned: Planned
        var note: RawNoteArchive.ImportedNote?
    }

    private func run(_ urls: [URL], removesSources: Bool) async {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-import-\(UUID().uuidString)", isDirectory: true)
        activity = ActivityCenter.shared.begin("zip を読んでいます", in: presenter?.view.window)
        defer {
            activity?.finish()
            activity = nil
            try? FileManager.default.removeItem(at: work)
        }

        let opened = await Task.detached(priority: .userInitiated) {
            NoteArchiveImportFlow.openArchives(urls, into: work, removesSources: removesSources)
        }.value

        var failures: [String] = []
        var unreadable: [String] = []
        var skippedNames = 0
        var candidates: [(source: RawNoteArchive.Source, candidate: RawNoteArchive.Candidate)] = []
        for item in opened {
            if let error = item.error {
                failures.append("「\(item.name)」: " + NoteExportCoordinator.importErrorMessage(error))
                continue
            }
            guard let source = item.source, let inspection = item.inspection else { continue }
            unreadable += inspection.unreadable
            skippedNames += inspection.skippedNames.count
            candidates += inspection.candidates.map { (source: source, candidate: $0) }
        }
        guard !candidates.isEmpty else {
            showSummary(Self.summaryText(notes: [], replaced: 0, failures: failures, unreadable: unreadable,
                                         skippedNames: skippedNames), openID: nil)
            return
        }

        // 同じノートがあるか。
        var matches: [Int: String] = [:]
        var claimed: Set<String> = []
        for (index, item) in candidates.enumerated() {
            if let local = localMatch(for: item.candidate.originalID), !claimed.contains(local) {
                matches[index] = local
                claimed.insert(local)
            }
        }
        var choice = ConflictChoice.newCopies
        if !matches.isEmpty {
            let titles = matches.keys.sorted().map { candidates[$0].candidate.title }
            let replaceable = matches.values.filter { !NoteLock.shared.isLocked($0) }.count
            activity?.update("取り込み方を選んでください", progress: nil)
            choice = await askConflicts(titles: titles, replaceable: replaceable)
            if choice == .cancel { return }
        }

        // 冊ごとの id。
        var planned: [Planned] = []
        var usedIDs: Set<String> = []
        for (index, item) in candidates.enumerated() {
            let candidate = item.candidate
            var targetID = NoteID.make()
            var replaces = false
            if let local = matches[index] {
                if choice == .replace, !NoteLock.shared.isLocked(local), !usedIDs.contains(local) {
                    targetID = local
                    replaces = true
                }
            } else if candidate.hasSyncVersions, RawNoteArchive.isSafeKey(candidate.originalID),
                      !usedIDs.contains(candidate.originalID), !store.exists(id: candidate.originalID) {
                targetID = candidate.originalID
            }
            usedIDs.insert(targetID)
            planned.append(Planned(source: item.source, candidate: candidate,
                                   placement: RawNoteArchive.Placement(prefix: candidate.prefix, targetID: targetID),
                                   replaces: replaces))
        }

        // 1冊ずつ作る（裏）。
        let total = planned.count
        let progress = Progress(totalUnitCount: Int64(total))
        activity?.update("ノートを取り込んでいます 0 / \(total)冊", progress: 0)
        let poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let done = Int(progress.completedUnitCount)
                self?.activity?.update("ノートを取り込んでいます \(done) / \(total)冊", progress: Double(done) / Double(max(total, 1)))
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        let locations = RawNoteArchive.Locations(notes: store.directory, images: store.images.directory, pdf: store.pdfDirectory)
        let items = planned
        let built = await Task.detached(priority: .userInitiated) { () -> [Built] in
            var results: [Built] = []
            for (index, item) in items.enumerated() {
                let note = try? RawNoteArchive.build(from: item.source, placement: item.placement, into: locations, stagePDF: true)
                results.append(Built(planned: item, note: note))
                progress.completedUnitCount = Int64(index + 1)
            }
            return results
        }.value
        poll.cancel()

        // 保存する（main）。
        store.flushAndWait()
        var saved: [RawNoteArchive.ImportedNote] = []
        var replaced = 0
        for result in built {
            let title = result.planned.candidate.title
            guard let note = result.note else {
                failures.append("「\(title)」を読めませんでした。")
                continue
            }
            if result.planned.replaces { prepareReplace(id: note.document.id) }
            do {
                try RawNoteArchive.commitStaged(note, into: locations)
                try store.saveImported(note.document, rawJSON: note.json)
                saved.append(note)
                if result.planned.replaces { replaced += 1 }
            } catch {
                RawNoteArchive.discardStaged(note)
                failures.append(FileErrorText.message("「\(title)」を保存できませんでした", error))
            }
        }
        if saved.count == 1, replaced == 0, !folder.isEmpty, let note = saved.first {
            library.placeImported(id: note.document.id, in: folder)
        } else {
            library.reload()
        }
        showSummary(Self.summaryText(notes: saved.map(\.summary), replaced: replaced, failures: failures,
                                     unreadable: unreadable, skippedNames: skippedNames),
                    openID: saved.count == 1 ? saved.first?.document.id : nil)
    }

    /// zip を作業用のフォルダへ写して調べる（裏で呼ぶ）。
    nonisolated private static func openArchives(_ urls: [URL], into work: URL, removesSources: Bool) -> [Opened] {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        let inbox = (try? fileManager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
            .map { $0.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path + "/" }
        var result: [Opened] = []
        for (index, url) in urls.enumerated() {
            let name = url.deletingPathExtension().lastPathComponent
            let copy = work.appendingPathComponent("\(index).zip")
            // ファイルアプリの外のファイルは、写す間だけ開いておく。
            let accessed = url.startAccessingSecurityScopedResource()
            let copyError: (any Error)?
            do {
                try fileManager.copyItem(at: url, to: copy)
                copyError = nil
            } catch {
                copyError = error
            }
            if accessed { url.stopAccessingSecurityScopedResource() }
            if let copyError {
                result.append(Opened(name: name, source: nil, inspection: nil, error: copyError))
                continue
            }
            // 「このアプリで開く」で Documents/Inbox に置かれた写し・ドロップの一時ファイルは、写したら消す。
            if removesSources || (inbox.map { url.standardizedFileURL.path.hasPrefix($0) } ?? false) {
                try? fileManager.removeItem(at: url)
            }
            do {
                let source = RawNoteArchive.Source.zip(try ZipArchive.Reader(url: copy))
                let inspection = try RawNoteArchive.inspect(source)
                result.append(Opened(name: name, source: source, inspection: inspection, error: nil))
            } catch {
                result.append(Opened(name: name, source: nil, inspection: nil, error: error))
            }
        }
        return result
    }

    /// zip のノートの id と同じノート（同じ id、または前にその id から取り込んだノート）の、本棚での id。
    private func localMatch(for originalID: String) -> String? {
        guard !originalID.isEmpty else { return nil }
        if library.document(id: originalID) != nil || store.exists(id: originalID) { return originalID }
        let all = library.documents + library.trash
        return all.first { $0.extra[RawNoteArchive.importedFromKey] == .string(originalID) }?.id
    }

    /// 置き換える前: 今の中身を履歴に残し、開いている編集画面を閉じる（古い中身を書き戻さないように）。
    private func prepareReplace(id: String) {
        if let old = try? store.load(id: id) {
            _ = try? NoteHistory.store(for: store).save(old, label: Self.historyLabel)
        }
        NotificationCenter.default.post(name: .documentStoreDidDeleteNote, object: store, userInfo: ["noteID": id])
    }

    // MARK: 聞く・知らせる

    private func topPresenter() -> UIViewController? {
        guard var top = presenter ?? (NotesWindowRouter.shared.activeSplit() as UIViewController?) else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private func askConflicts(titles: [String], replaceable: Int) async -> ConflictChoice {
        guard let top = topPresenter() else { return .newCopies }
        let shown = titles.prefix(3).map { "「\($0)」" }.joined()
        let more = titles.count > 3 ? "ほか\(titles.count - 3)冊" : ""
        var lines = ["\(shown)\(more)と同じノートが、本棚にあります。"]
        if replaceable > 0 {
            lines.append("置き換えると、今の中身は履歴（\(Self.historyLabel)）に残してから入れ替えます。")
        }
        if replaceable < titles.count {
            lines.append("ロックしたノートは置き換えず、新しく取り込みます。")
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<ConflictChoice, Never>) in
            let alert = UIAlertController(title: "同じノートがあります", message: lines.joined(separator: "\n"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "新しく取り込む", style: .default) { _ in
                continuation.resume(returning: .newCopies)
            })
            if replaceable > 0 {
                alert.addAction(UIAlertAction(title: "同じノートを置き換える", style: .destructive) { _ in
                    continuation.resume(returning: .replace)
                })
            }
            alert.addAction(UIAlertAction(title: "やめる", style: .cancel) { _ in
                continuation.resume(returning: .cancel)
            })
            top.present(alert, animated: true)
        }
    }

    private func showSummary(_ text: (title: String, message: String), openID: String?) {
        guard let top = topPresenter() else { return }
        let alert = UIAlertController(title: text.title, message: text.message, preferredStyle: .alert)
        if let openID {
            alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
            let openAction = UIAlertAction(title: "開く", style: .default) { [open] _ in open(openID) }
            alert.addAction(openAction)
            alert.preferredAction = openAction
        } else {
            alert.addAction(UIAlertAction(title: "OK", style: .default))
        }
        top.present(alert, animated: true)
    }

    /// 終わりの知らせの文（何冊・何ページ・取り込めなかったもの）。
    nonisolated static func summaryText(notes: [RawNoteArchive.NoteSummary], replaced: Int, failures: [String],
                                        unreadable: [String], skippedNames: Int) -> (title: String, message: String) {
        var lines: [String] = []
        let pages = notes.reduce(0) { $0 + $1.pages }
        if !notes.isEmpty {
            var parts = ["\(pages)ページ"]
            let counts: [(count: Int, label: String, unit: String)] = [
                (notes.reduce(0) { $0 + $1.strokes }, "線", "本"),
                (notes.reduce(0) { $0 + $1.stickers }, "付箋", "枚"),
                (notes.reduce(0) { $0 + $1.textNotes }, "テキスト", "個"),
                (notes.reduce(0) { $0 + $1.imageNotes }, "画像", "枚"),
                (notes.reduce(0) { $0 + $1.questions }, "質問の印", "個"),
            ]
            for item in counts where item.count > 0 {
                parts.append("\(item.label) \(item.count)\(item.unit)")
            }
            lines.append(parts.joined(separator: "・"))
            if notes.count > 1 {
                for note in notes.prefix(8) { lines.append("・「\(note.title)」\(note.pages)ページ") }
                if notes.count > 8 { lines.append("・ほか\(notes.count - 8)冊") }
            }
        }
        if replaced > 0 {
            lines.append("\(replaced)冊は同じノートを置き換えました（前の中身は履歴に残しています）。")
        }
        let withProblems = notes.filter { !$0.problems.isEmpty }
        if !withProblems.isEmpty {
            lines.append("")
            lines.append("取り込めなかったもの:")
            for note in withProblems.prefix(6) {
                lines.append("「\(note.title)」: " + note.problems.joined(separator: "、"))
            }
            if withProblems.count > 6 { lines.append("ほか\(withProblems.count - 6)冊") }
            lines.append("外した部品は、元の形のままノートの中に残しています。")
        }
        if !unreadable.isEmpty {
            lines.append("読めなかったノート: " + unreadable.prefix(5).map { "「\($0)」" }.joined())
        }
        lines += failures.prefix(6)
        if skippedNames > 0 {
            lines.append("zip の外を指す名前のファイル \(skippedNames)個は飛ばしました。")
        }
        let title: String
        if notes.isEmpty {
            title = "取り込めませんでした"
        } else if withProblems.isEmpty && failures.isEmpty && unreadable.isEmpty {
            title = "\(notes.count)冊を取り込みました"
        } else {
            title = "\(notes.count)冊を取り込みました（一部を除く）"
        }
        return (title, lines.joined(separator: "\n"))
    }

    // MARK: ドラッグ＆ドロップ

    /// 外の app から落とされたものに zip があるか。
    static func canAccept(_ session: UIDropSession) -> Bool {
        session.localDragSession == nil && session.hasItemsConforming(toTypeIdentifiers: [UTType.zip.identifier])
    }

    /// 落とされた zip を一時ファイルへ写す（項目の URL は読み込みの間しか使えないため）。
    static func loadDroppedArchives(_ providers: [NSItemProvider]) async -> [URL] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-drop-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (index, provider) in providers.enumerated()
        where provider.hasItemConformingToTypeIdentifier(UTType.zip.identifier) {
            let target = folder.appendingPathComponent("\(index).zip")
            let copied = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.zip.identifier) { url, _ in
                    guard let url else {
                        continuation.resume(returning: false)
                        return
                    }
                    do {
                        try FileManager.default.copyItem(at: url, to: target)
                        continuation.resume(returning: true)
                    } catch {
                        continuation.resume(returning: false)
                    }
                }
            }
            if copied { urls.append(target) }
        }
        return urls
    }
}
