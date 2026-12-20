import UIKit

/// x-callback-url の返し先。
struct ExternalCallbacks: Equatable, Sendable {
    var success: URL?
    var error: URL?
    var cancel: URL?

    var isEmpty: Bool { success == nil && error == nil && cancel == nil }

    /// 確認の画面に出す返し先（scheme と host だけ）。
    var target: String? {
        guard let url = success ?? error ?? cancel, let scheme = url.scheme else { return nil }
        if let host = url.host, !host.isEmpty { return "\(scheme)://\(host)" }
        return "\(scheme):"
    }
}

/// `printnote://` のリンクの中身。
enum ExternalURLRequest: Equatable, Sendable {
    /// printnote://open?note=ID&page=N（N は1から）
    case open(note: String, page: Int?)
    /// printnote://action?name=…&args=<JSON>&x-success=…&x-error=…&x-cancel=…
    case action(name: String, args: SecretaryObject, callbacks: ExternalCallbacks)
}

enum ExternalURLParseError: Error, Equatable, Sendable {
    /// このアプリの外からの操作のリンクではない（ほかの処理に回す）。
    case notExternalCommand
    case missing(String)
    case badArgs(String)
    case badCallback(String)

    var message: String {
        switch self {
        case .notExternalCommand: "このリンクは外からの操作ではありません"
        case .missing(let key): "リンクに「\(key)」がありません"
        case .badArgs(let why): "リンクの args が読めません（\(why)）"
        case .badCallback(let key): "リンクの \(key) が使えない形です"
        }
    }
}

/// `printnote://` のリンクを読む・結果を返すリンクを作る（純粋な関数）。
enum ExternalURL {
    nonisolated static let scheme = "printnote"

    /// リンクを読む。open / action 以外（共有の受け取りなど）は `.notExternalCommand`。
    /// `printnote://x-callback-url/action?...` の形も読む。
    nonisolated static func parse(_ url: URL) -> Result<ExternalURLRequest, ExternalURLParseError> {
        guard url.scheme?.lowercased() == scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.notExternalCommand)
        }
        var command = (components.host ?? "").lowercased()
        let pathParts = components.path.split(separator: "/").map { String($0).lowercased() }
        if command == "x-callback-url" || command.isEmpty {
            command = pathParts.first ?? ""
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] where query[item.name] == nil {
            query[item.name] = item.value ?? ""
        }
        switch command {
        case "open":
            guard let note = nonEmpty(query["note"] ?? query["id"]) else { return .failure(.missing("note")) }
            let page = query["page"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0 >= 1 ? $0 : nil }
            return .success(.open(note: note, page: page))
        case "action", "run":
            guard let name = nonEmpty(query["name"] ?? query["action"]) else { return .failure(.missing("name")) }
            var args: SecretaryObject = [:]
            if let raw = query["args"], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let json = SecretaryJSON.parse(Data(raw.utf8)) else { return .failure(.badArgs("JSON ではありません")) }
                guard let object = json.object else { return .failure(.badArgs("{ ... } のオブジェクトにしてください")) }
                args = object
            }
            var found: [String: URL] = [:]
            for key in ["x-success", "x-error", "x-cancel"] {
                guard let raw = nonEmpty(query[key]) else { continue }
                guard let callback = callbackURL(raw) else { return .failure(.badCallback(key)) }
                found[key] = callback
            }
            let callbacks = ExternalCallbacks(success: found["x-success"], error: found["x-error"], cancel: found["x-cancel"])
            return .success(.action(name: name, args: args, callbacks: callbacks))
        default:
            return .failure(.notExternalCommand)
        }
    }

    /// 返し先として使える URL（scheme があり、javascript: や file: ではないもの）。
    nonisolated static func callbackURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let s = url.scheme?.lowercased(), !s.isEmpty else { return nil }
        if ["javascript", "file", "data"].contains(s) { return nil }
        return url
    }

    /// 問い合わせの項目の名前・値として安全な形に逃がす（`&` `=` `+` `?` `#` も逃がす）。
    nonisolated static func encodeQueryComponent(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// 返し先に、結果を問い合わせの項目として足す（もとの項目は残す）。
    nonisolated static func appending(_ items: [(String, String)], to base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        var list = components.percentEncodedQueryItems ?? []
        for (name, value) in items {
            list.append(URLQueryItem(name: encodeQueryComponent(name), value: encodeQueryComponent(value)))
        }
        components.percentEncodedQueryItems = list
        return components.url
    }

    /// 成功の返し先（result=1行の結果、data=JSON）。
    nonisolated static func successURL(_ base: URL, result: ExternalActionResult) -> URL? {
        var items: [(String, String)] = [("result", result.summary)]
        if let json = result.dataJSON { items.append(("data", json)) }
        return appending(items, to: base)
    }

    /// 失敗の返し先（x-callback-url の決まりどおり errorMessage と errorCode）。
    nonisolated static func errorURL(_ base: URL, message: String, code: Int = 1) -> URL? {
        appending([("errorMessage", message), ("errorCode", String(code))], to: base)
    }

    /// ノートを開くリンク・命令のリンクを作る（設定の画面の例・書き出し用）。
    nonisolated static func openLink(note: String, page: Int? = nil) -> URL? {
        var items: [(String, String)] = [("note", note)]
        if let page { items.append(("page", String(page))) }
        return link("open", items)
    }

    nonisolated static func actionLink(name: String, args: SecretaryObject = [:], success: String? = nil) -> URL? {
        var items: [(String, String)] = [("name", name)]
        if !args.isEmpty {
            items.append(("args", String(decoding: SecretaryJSON.object(args).canonicalData, as: UTF8.self)))
        }
        if let success { items.append(("x-success", success)) }
        return link("action", items)
    }

    private nonisolated static func link(_ command: String, _ items: [(String, String)]) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = command
        c.percentEncodedQueryItems = items.map {
            URLQueryItem(name: encodeQueryComponent($0.0), value: encodeQueryComponent($0.1))
        }
        return c.url
    }

    private nonisolated static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// ノートを開く口（外枠が `handler` を付ける）。付く前に頼まれたら、付いたときに開く。
@MainActor
final class ExternalOpenRouter {
    static let shared = ExternalOpenRouter()

    /// ノートを開く（ページは0から）。
    var handler: (@MainActor (_ noteID: String, _ pageIndex: Int?) -> Void)? {
        didSet { flush() }
    }
    private var pending: (String, Int?)?

    func open(noteID: String, pageIndex: Int?) {
        pending = (noteID, pageIndex)
        flush()
    }

    private func flush() {
        guard let handler, let request = pending else { return }
        pending = nil
        handler(request.0, request.1)
    }

    /// 本物のつなぎ方: いちばん前のウインドウ（iPad の複数ウインドウでは、操作中のウインドウ）で、ロックの確認つきで開く。
    static func libraryHandler() -> @MainActor (String, Int?) -> Void {
        { noteID, pageIndex in
            NotesWindowRouter.shared.openNoteInActiveWindow(id: noteID, pageIndex: pageIndex)
        }
    }
}

/// `printnote://open` と `printnote://action` を受ける。
@MainActor
final class ExternalURLHandler {
    static let shared = ExternalURLHandler()

    /// 開く関数（テストで差し替える）。
    var openExternal: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    var confirm: @MainActor (ExternalConfirmationRequest) async -> Bool = { await ExternalConfirmationPresenter.ask($0) }
    var runner: @MainActor () -> ExternalActionRunner = { ExternalActionRunner.shared }
    var showMessage: @MainActor (String, String) -> Void = { ExternalConfirmationPresenter.show(title: $0, message: $1) }

    /// 外からの操作のリンクなら受けて true。ほかのリンク（共有の受け取りなど）は false。
    @discardableResult
    func handle(_ url: URL) -> Bool {
        // ウィジェット・コントロールセンター・ホーム画面のクイックアクションと同じ入口（printnote://scan など）。
        if url.scheme?.lowercased() == ExternalURL.scheme, let action = Self.quickAction(host: url.host) {
            QuickActions.shared.run(action)
            return true
        }
        switch ExternalURL.parse(url) {
        case .failure(.notExternalCommand):
            return false
        case .failure(let error):
            showMessage("リンクを開けません", error.message)
            return true
        case .success(.open(let note, let page)):
            ExternalOpenRouter.shared.open(noteID: note, pageIndex: page.map { $0 - 1 })
            return true
        case .success(.action(let name, let args, let callbacks)):
            Task { await self.runAction(name: name, args: args, callbacks: callbacks) }
            return true
        }
    }

    /// printnote://scan ・ new ・ review ・ agenda ・ secretary ・ sapuri → クイックアクション。
    static func quickAction(host: String?) -> QuickAction? {
        switch (host ?? "").lowercased() {
        case "scan": .scan
        case "new": .newNote
        case "review": .todayReview
        case "agenda": .agenda
        case "secretary": .secretary
        case "sapuri": .sapuri
        default: nil
        }
    }

    /// 命令を動かして、返し先があれば結果を返す（書く命令は必ず確かめる）。
    func runAction(name: String, args: SecretaryObject, callbacks: ExternalCallbacks) async {
        do {
            let result = try await runner().run(name: name, args: args, source: .url,
                                                callbackTarget: callbacks.target, confirm: confirm)
            if let base = callbacks.success, let url = ExternalURL.successURL(base, result: result) {
                openExternal(url)
            } else if callbacks.isEmpty {
                showMessage("実行しました", result.summary)
            }
        } catch is ExternalActionDeclined {
            if let base = callbacks.cancel {
                openExternal(base)
            } else if let base = callbacks.error, let url = ExternalURL.errorURL(base, message: "やめました", code: 2) {
                openExternal(url)
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            if let base = callbacks.error, let url = ExternalURL.errorURL(base, message: message) {
                openExternal(url)
            } else {
                showMessage("実行できませんでした", message)
            }
        }
    }
}
