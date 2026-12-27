import CoreShims

/// ページの絵を家のサーバーで作る。材料（プリントの画像・PDF・貼った画像）は blobs から取り、手元に置いて使い回す。
@MainActor
final class ServerPageImages {
    private let api: any HomeSyncAPI
    private let state: any HomeSyncStateStore
    private let imageDirectory: URL
    private let pdfCache: URL
    /// 手元に置く PDF の合計の上限（古く使ったものから消す）。
    static let pdfCacheLimit = 600 * 1024 * 1024

    init(api: any HomeSyncAPI, state: any HomeSyncStateStore, imageDirectory: URL, pdfCache: URL) {
        self.api = api
        self.state = state
        self.imageDirectory = imageDirectory
        self.pdfCache = pdfCache
        try? FileManager.default.createDirectory(at: pdfCache, withIntermediateDirectories: true)
    }

    func environment() -> SecretaryPageImageEnvironment {
        let api = self.api
        return SecretaryPageImageEnvironment(
            openPage: { nil },
            isLocked: { _ in false }, // ロックしたノートは、ここへ来る前に端末へ回す（NoteWorker）。
            render: { [weak self] request in await self?.render(request) },
            shelf: SecretaryPageImageShelf(
                upload: { key, data in
                    do {
                        try await api.uploadBlob(key, data)
                        return true
                    } catch { return false }
                },
                remove: { key in
                    guard key.hasPrefix(SecretaryPageImageShelf.keyPrefix) else { return true }
                    do {
                        try await api.deleteBlob(key)
                        return true
                    } catch { return false }
                }))
    }

    /// ノートの PDF の対応表（ページの id → 番号）。PDF の無いノートは nil。
    func pdfMap(_ noteID: String) async throws -> [String: Int]? {
        guard let row = try await api.get("kv", HomeSyncRecordID.kv("pdfPages:\(noteID)")), row["deleted"] != .bool(true),
              let pages = SyncJSON.object(SyncJSON.object(row["data"])?["pages"]) else { return nil }
        var out: [String: Int] = [:]
        for (page, value) in pages {
            if let n = SyncJSON.number(value), n >= 0, n == n.rounded(), n < 1_000_000 { out[page] = Int(n) }
        }
        return out
    }

    private func fetchImages(_ keys: Set<String>) async {
        for key in keys where HomeSyncFiles.isSafeBlobKey(key) {
            let file = imageDirectory.appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: file.path) { continue }
            guard let data = try? await api.downloadBlob(key) else { continue }
            if (try? data.write(to: file, options: .atomic)) != nil { state.set("blob:\(key)", .bool(true)) }
        }
    }

    private func fetchPDF(_ noteID: String) async -> URL? {
        let key = "pdf/\(noteID).pdf"
        guard let path = try? await api.blobFilePaths([key])[key] else { return nil }
        let name = Insecure.SHA1.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() + ".pdf"
        let file = pdfCache.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? await api.downloadBlob(key, path: path), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
            trimPDFs(keeping: name)
        }
        return file
    }

    private func trimPDFs(keeping name: String) {
        let manager = FileManager.default
        var files = ((try? manager.contentsOfDirectory(atPath: pdfCache.path)) ?? []).compactMap { n -> (String, Int64, Date)? in
            guard let stamp = NoteFileCoordinator.stamp(of: pdfCache.appendingPathComponent(n)) else { return nil }
            return (n, stamp.size, stamp.modified)
        }.sorted { $0.2 < $1.2 }
        var total = files.reduce(0) { $0 + $1.1 }
        while total > Self.pdfCacheLimit, let oldest = files.first {
            files.removeFirst()
            if oldest.0 == name { continue }
            try? manager.removeItem(at: pdfCache.appendingPathComponent(oldest.0))
            total -= oldest.1
        }
    }

    func render(_ request: SecretaryPageImageRequest) async -> SecretaryPageImage? {
        guard request.page.imageWidth > 0, request.page.imageHeight > 0, let helper = ServerHelper.shared else { return nil }
        let page = request.page.visibleForRendering
        let area = PageExportArea.rect(for: page)
        var ask: JSONObject = ["do": .string("render"), "images": .string(imageDirectory.path)]
        var hasPDF = false
        var map: [String: Int] = [:]
        // 対応表を読めなかった時も「背景が無いかもしれない」と伝える。
        do { map = try await pdfMap(request.noteID) ?? [:] } catch { hasPDF = true }
        if request.page.showsBackground, !page.usesTemplate, let index = map[page.id] {
            hasPDF = true
            if let pdf = await fetchPDF(request.noteID) {
                ask["pdf"] = .string(pdf.path)
                ask["pdfPage"] = .number(Double(index))
            }
        }
        await fetchImages(Set([page.imageKey] + page.imageNotes.map(\.imageKey)).subtracting([""]))
        guard var json = try? ServerNoteRepository.json(page) else { return nil }
        // 図形の線は、アプリと同じ計算で輪郭の点にして渡す。
        json["strokes"] = SyncJSON.list(SyncJSON.maps(json["strokes"]).enumerated().map { i, raw in
            let stroke = page.strokes[i]
            guard stroke.shape != nil, stroke.points.count >= 2 else { return raw }
            var out = raw
            out["pts"] = .array(StrokeShapeGeometry.densePolyline(stroke).flatMap { [.number(Double($0.x)), .number(Double($0.y))] })
            for key in ["prs", "ws", "hs", "op", "az", "al", "ts", "ss"] { out[key] = nil }
            return out
        })
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("note-page-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: out) }
        ask["page"] = .object(json)
        ask["folded"] = .array(page.textNotes.filter(\.isFoldable).map { note in
            .object(["id": .string(note.id), "title": .string(note.foldHeaderText), "header": .number(FoldingStickyGeometry.headerHeight(note)),
                     "folded": .bool(note.isFolded)])
        })
        ask["area"] = .array([area.minX, area.minY, area.width, area.height].map { .number(Double($0)) })
        if let c = request.crop { ask["crop"] = .array([c.minX, c.minY, c.width, c.height].map { .number(Double($0)) }) }
        ask["out"] = .string(out.path)
        let query = ask
        let answer = await Task.detached { helper.ask(query) }.value
        guard let answer, let jpeg = try? Data(contentsOf: out), let w = SyncJSON.number(answer["width"]),
              let h = SyncJSON.number(answer["height"]) else { return nil }
        let expects = request.page.showsBackground && (hasPDF || !page.imageKey.isEmpty)
        return SecretaryPageImage(jpeg: jpeg, width: Int(w), height: Int(h), backgroundMissing: expects && answer["background"] != .bool(true))
    }
}
