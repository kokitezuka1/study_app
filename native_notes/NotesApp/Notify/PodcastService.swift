import AVFoundation
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Podcast の形式（NotebookLM の音声概要の種類）。
enum PodcastFormat: String, CaseIterable, Sendable {
    case deepDive = "deep_dive"
    case brief
    case critique
    case debate

    var label: String {
        switch self {
        case .deepDive: "深掘り"
        case .brief: "要約"
        case .critique: "批評"
        case .debate: "討論"
        }
    }
}

enum PodcastLength: String, CaseIterable, Sendable {
    case short
    case standard = "default"
    case long

    var label: String {
        switch self {
        case .short: "短め"
        case .standard: "標準"
        case .long: "長め"
        }
    }
}

/// サーバーで作っている Podcast 1件。保存の形は今のアプリと同じ（id・doc・title・at・page）。
struct PodcastJob: Equatable, Sendable {
    var id: String
    var docId: String
    var title: String
    var startedAt: Date
    var pageIndex: Int
    var state = "queued"
    var stage = "順番を待っています"
    var error: String?

    var finished: Bool { state == "done" || state == "error" || state == "saved" }

    var dictionary: [String: Any] {
        ["id": id, "doc": docId, "title": title, "at": Int(startedAt.timeIntervalSince1970 * 1000), "page": pageIndex]
    }

    init(id: String, docId: String, title: String, startedAt: Date, pageIndex: Int) {
        self.id = id
        self.docId = docId
        self.title = title
        self.startedAt = startedAt
        self.pageIndex = pageIndex
    }

    init?(dictionary raw: Any?) {
        guard let map = raw as? [String: Any], let id = map["id"] as? String else { return nil }
        self.init(
            id: id,
            docId: map["doc"] as? String ?? "",
            title: map["title"] as? String ?? "Podcast",
            startedAt: Date(timeIntervalSince1970: Double((map["at"] as? NSNumber)?.int64Value ?? 0) / 1000),
            pageIndex: (map["page"] as? NSNumber)?.intValue ?? 0
        )
    }
}

/// できた Podcast の音声の置き場（ノートの「録音の一覧」を移したら、その担当がこれに合わせる）。
@MainActor
protocol PodcastAudioSink: AnyObject {
    func savePodcast(docId: String, audio: Data, title: String, duration: TimeInterval, pageIndex: Int) throws
}

/// 録音の一覧がまだ無い間の置き場: Application Support/podcasts/<ノートid>/<時刻>.m4a と、同じ名前の .json（題・長さ・ページ）。
@MainActor
final class PodcastFileSink: PodcastAudioSink {
    let directory: URL

    init(directory: URL? = nil) {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? base.appendingPathComponent("podcasts", isDirectory: true)
    }

    func savePodcast(docId: String, audio: Data, title: String, duration: TimeInterval, pageIndex: Int) throws {
        let folder = directory.appendingPathComponent(docId.isEmpty ? "_" : docId, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = NoteID.make()
        try audio.write(to: folder.appendingPathComponent("\(name).m4a"), options: .atomic)
        let meta: [String: Any] = ["title": title, "duration": duration, "page": pageIndex, "at": Int(Date().timeIntervalSince1970 * 1000)]
        let data = try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
        try data.write(to: folder.appendingPathComponent("\(name).json"), options: .atomic)
    }

    /// そのノートの Podcast（新しい順）。
    func files(docId: String) -> [URL] {
        let folder = directory.appendingPathComponent(docId, isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}

/// NotebookLM の音声概要（Podcast）を自宅サーバー経由で作る（今のアプリの PodcastService）。
///
/// サーバーが Claude でノートを書き起こし、NotebookLM に音声を作らせる。数分〜十数分かかるので、
/// 8秒ごとに進み具合を聞き、できたら `audioSink` に渡す。閉じても、次に開いたときに続きを待つ（`resume`）。
@MainActor
final class PodcastService {
    static let shared = PodcastService()
    static let didChange = Notification.Name("PrintNotePodcastServiceDidChange")
    /// できあがった（object は PodcastJob を包んだ PodcastJobBox）。
    static let didComplete = Notification.Name("PrintNotePodcastServiceDidComplete")
    private static let defaultsKey = "podcastJobs"
    /// 送るページの上限。
    static let maxPages = 30

    private let defaults: UserDefaults
    var makeClient: @MainActor () -> NotifyHomeServerClient = { NotifyHomeServerClient() }
    var audioSink: PodcastAudioSink = PodcastFileSink()
    private(set) var jobs: [PodcastJob] = []
    private var poller: Timer?
    private var polling = false
    private var resumed = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// 前回の起動で待っていた Podcast の続きを待つ（起動時に1回）。
    func resume() {
        guard !resumed else { return }
        resumed = true
        let saved = defaults.array(forKey: Self.defaultsKey) ?? []
        jobs = saved.compactMap { PodcastJob(dictionary: $0) }
        if !jobs.isEmpty { startPolling() }
    }

    private func persist() {
        defaults.set(jobs.filter { !$0.finished }.map(\.dictionary), forKey: Self.defaultsKey)
    }

    func jobs(for docId: String) -> [PodcastJob] {
        jobs.filter { $0.docId == docId }
    }

    /// サーバーで作り始める。`pageImages` はページの画像（PNG・JPEG。長辺 1568 の JPEG にして送る）。
    @discardableResult
    func start(
        docId: String,
        title: String,
        pageImages: [Data],
        pageIndex: Int,
        format: PodcastFormat = .deepDive,
        length: PodcastLength = .standard,
        instructions: String = ""
    ) async throws -> PodcastJob {
        let client = makeClient()
        guard client.settings.hasAI else {
            throw NotifyServerError(problem: .missing(["家のサーバーのアドレスか「AIの合言葉」"]))
        }
        let limited = Array(pageImages.prefix(Self.maxPages))
        let body = try await Task.detached(priority: .userInitiated) {
            try PodcastService.requestBody(
                title: title, format: format, length: length, instructions: instructions, images: limited
            )
        }.value
        let response = try await client.request(
            "POST", "/ai/podcast", body: body, contentType: "application/json", timeout: 3 * 60
        )
        let json = response.json()
        guard response.ok else {
            if json["loggedIn"] as? Bool == false {
                throw NotifyServerError(message: "サーバーのNotebookLMにログインしていません。Macで一度ログインしてください", statusCode: response.statusCode)
            }
            if [401, 403].contains(response.statusCode) {
                throw NotifyServerError(problem: .wrongPassphrase(.aiToken), statusCode: response.statusCode)
            }
            throw NotifyServerError(
                message: "Podcastを作り始められませんでした(\(response.statusCode)): \(json["error"] as? String ?? "")",
                statusCode: response.statusCode
            )
        }
        guard let id = json["job"] as? String, !id.isEmpty else {
            throw NotifyServerError(message: "サーバーの返事を読めませんでした")
        }
        let job = PodcastJob(id: id, docId: docId, title: title, startedAt: Date(), pageIndex: pageIndex)
        jobs.append(job)
        persist()
        startPolling()
        changed()
        return job
    }

    /// 送る JSON（今のアプリと同じ項目）。
    nonisolated static func requestBody(
        title: String, format: PodcastFormat, length: PodcastLength, instructions: String, images: [Data]
    ) throws -> Data {
        let prepared = images.compactMap { prepareImageForAI($0) }
        let payload: [String: Any] = [
            "title": title,
            "format": format.rawValue,
            "length": length.rawValue,
            "language": "ja",
            "instructions": instructions,
            "images": prepared.map { ["mediaType": "image/jpeg", "data": $0.base64EncodedString()] },
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    /// 長辺 1568 以内の JPEG（品質 0.82）にする。小さな JPEG はそのまま（今のアプリの AiImageCache.prepare）。
    nonisolated static func prepareImageForAI(_ data: Data, maxSide: Int = 1568) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let isJPEG = data.count > 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
        if max(w, h) <= maxSide, isJPEG, data.count < 1500 * 1024 { return data }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxSide, max(w, h)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    // MARK: 進み具合

    private func startPolling() {
        if poller == nil {
            poller = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { _ in
                Task { @MainActor in await PodcastService.shared.poll() }
            }
        }
        Task { await poll() }
    }

    func poll() async {
        guard !polling else { return }
        polling = true
        defer {
            polling = false
            changed()
        }
        let client = makeClient()
        for id in jobs.filter({ !$0.finished }).map(\.id) {
            do {
                let json = try await client.request("GET", "/ai/podcast/\(id)").json()
                guard let index = jobs.firstIndex(where: { $0.id == id }) else { continue }
                jobs[index].state = json["state"] as? String ?? jobs[index].state
                jobs[index].stage = json["stage"] as? String ?? jobs[index].stage
                jobs[index].error = json["error"] as? String
                if jobs[index].state == "missing" {
                    jobs[index].state = "error"
                    jobs[index].error = "サーバーに作業が見つかりませんでした"
                }
                if jobs[index].state == "done" { await save(client: client, id: id) }
            } catch {
                // 家のネットワークにいないときは、つながるまで待つ。
            }
        }
        let now = Date()
        jobs.removeAll { $0.finished && now.timeIntervalSince($0.startedAt) > 6 * 3600 }
        persist()
        if jobs.allSatisfy(\.finished) {
            poller?.invalidate()
            poller = nil
        }
    }

    private func save(client: NotifyHomeServerClient, id: String) async {
        guard let response = try? await client.request("GET", "/ai/podcast/\(id)/audio", timeout: 5 * 60),
              response.ok, !response.data.isEmpty,
              let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs[index]
        let duration = (try? AVAudioPlayer(data: response.data))?.duration ?? 0
        do {
            try audioSink.savePodcast(docId: job.docId, audio: response.data, title: job.title, duration: duration, pageIndex: job.pageIndex)
        } catch {
            return
        }
        guard let after = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[after].state = "saved"
        jobs[after].stage = "録音の一覧に入れました"
        NotificationCenter.default.post(name: Self.didComplete, object: PodcastJobBox(jobs[after]))
    }
}

/// 通知で運ぶための箱（Notification の object は AnyObject）。
final class PodcastJobBox: Sendable {
    let job: PodcastJob
    init(_ job: PodcastJob) { self.job = job }
}

/// Podcast に送るページの画像を作る（背景・手書き・画像・テキストを1枚に描く。一覧の絵と同じ描き方）。
enum PodcastPageImages {
    /// `allPages` なら最初の30ページ、そうでなければ `currentPage` だけ。裏で描いて PNG で返す。
    @MainActor
    static func render(document: StudyDocument, store: DocumentStore, allPages: Bool, currentPage: Int) async -> [Data] {
        let pages: [StudyPage]
        if allPages {
            pages = Array(document.pages.prefix(PodcastService.maxPages))
        } else if document.pages.indices.contains(currentPage) {
            pages = [document.pages[currentPage]]
        } else {
            pages = []
        }
        let imageDirectory = store.images.directory
        let pdfURL = store.pdfURL(noteID: document.id)
        let pageMapURL = store.pageMapURL(noteID: document.id)
        return await Task.detached(priority: .userInitiated) {
            let map = (try? Data(contentsOf: pageMapURL)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
            let importer = map.isEmpty ? nil : try? PDFPageImporter(url: pdfURL)
            let width = 1568.0
            return pages.compactMap { page -> Data? in
                var background: CGImage?
                if !page.usesTemplate, let importer, let index = map[page.id],
                   let size = try? importer.pageSize(at: index), size.width > 0 {
                    background = try? importer.renderImage(pageAt: index, pixelsPerPoint: width / size.width)
                }
                if background == nil {
                    background = PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: Int(width * 1.5))
                }
                return NoteThumbnailRenderer.draw(page: page, background: background, imageDirectory: imageDirectory, pixelWidth: width)?
                    .jpegData(compressionQuality: 0.85)
            }
        }.value
    }
}
