import CoreShims

/// 絵を扱う小さな助手（同じフォルダの note_render.py。Pillow と pdftoppm を使う）。
/// 画像の取り込み・用紙の絵・ページの絵だけを頼む。ノートのデータは渡すだけで、書かせない。
struct ServerHelper: Sendable {
    /// 実行ファイルと引数（例: ["/usr/bin/python3", ".../note_render.py"]）。
    var command: [String]
    var timeout: TimeInterval = 60

    nonisolated(unsafe) static var shared: ServerHelper?

    /// 頼みを JSON で渡し、答えの JSON を受け取る。失敗（ok でない・落ちた・時間切れ）は nil。
    func ask(_ request: JSONObject) -> JSONObject? {
        guard let executable = command.first else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("note-helper-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        // パイプは大きな中身で詰まるので、ファイルで受け渡す。
        let input = folder.appendingPathComponent("in.json"), output = folder.appendingPathComponent("out.json")
        guard (try? SyncJSON.encode(request).write(to: input)) != nil else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst()) + [input.path, output.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let limit = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < limit { usleep(5_000) }
        if process.isRunning {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0, let data = try? Data(contentsOf: output),
              let answer = SyncJSON.decodeObject(data), answer["ok"] == .bool(true) else { return nil }
        return answer
    }
}

extension ImageStore {
    /// 取り込む（向きを直す・縮める・書く）。アプリの importImage と同じ決まり（透ける画像は PNG、ほかは JPEG）。
    nonisolated static func importImage(_ data: Data, into directory: URL, maxPixel: Int = maxPixel) -> ImportedImage? {
        let name = NoteID.make()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("note-image-\(UUID().uuidString)")
        guard (try? data.write(to: source)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: source) }
        let answer = ServerHelper.shared?.ask([
            "do": .string("import"), "file": .string(source.path), "directory": .string(directory.path), "name": .string(name),
            "maxPixel": .number(Double(maxPixel)),
        ])
        guard let answer, let key = SyncJSON.string(answer["key"]), let w = SyncJSON.number(answer["width"]),
              let h = SyncJSON.number(answer["height"]), w > 0, h > 0 else { return nil }
        return ImportedImage(key: key, pixelWidth: w, pixelHeight: h)
    }
}

/// 用紙の絵（アプリの PageTemplateRenderer と同じ寸法・色。描くのは助手）。
enum PageTemplateRenderer {
    nonisolated static func write(_ template: PageTemplate, width: Double, height: Double, into directory: URL) -> String? {
        let w = min(max(width.rounded(), 320), 4096), h = min(max(height.rounded(), 320), 4096)
        let key = NoteID.make() + ".png"
        let answer = ServerHelper.shared?.ask([
            "do": .string("template"), "file": .string(directory.appendingPathComponent(key).path),
            "width": .number(w), "height": .number(h), "style": .string(template.style.rawValue),
            "background": .number(Double(template.paper.background)), "line": .number(Double(template.paper.line)),
            "dot": .number(Double(template.paper.dot)),
            "spacing": .number(min(max(template.spacingMm, 4), 20) * w / 210),
        ])
        return answer == nil ? nil : key
    }
}
