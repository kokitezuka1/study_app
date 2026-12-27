import Foundation

/// 予定・目標・受講予定表・朝のまとめ（AgendaHub）を、家のサーバーの同期につなぐ
/// （今のアプリの AgendaService / StudyGoals / SapuriService / BriefService の attach と同じキー）。
/// - 受け取る: `agenda:{日付}`・`agendaChecks:{日付}`・`diaryStatus`・`brief:{日付}`・`briefChange:{日付}`・
///   `studyGoals`・`goalCoach`・`sapuri:schedule`・`sapuri:selfReport` を `AgendaHub.receiveKV` に渡す。
///   手元にしか無いチェックがあって合わせた値を返されたら、送り返す（今のアプリと同じ）。
/// - 送る・読む: `AgendaHub.connect(remote:)` に `HomeSyncAgendaRemote` を渡し、各機能が直接 kv を読み書きする。
@MainActor
final class AgendaSyncBridge {
    /// 受け取る kv のキーの頭。
    static let prefixes = ["agenda:", "agendaChecks:", "diaryStatus", "brief:", "briefChange:",
                           StudyGoals.key, StudyGoals.coachKey, SapuriService.scheduleKey, SapuriService.selfReportKey]
    /// 頭ではなくキーそのもの（後ろに何か付いたキーは使わない。今のアプリの `if (id.isNotEmpty) return;`）。
    static let exactKeys: Set<String> = ["diaryStatus", StudyGoals.key, StudyGoals.coachKey,
                                         SapuriService.scheduleKey, SapuriService.selfReportKey]

    let hub: AgendaHub

    init(hub: AgendaHub) {
        self.hub = hub
    }

    /// 届いた kv を渡す。送り返す値があれば返す。
    func receive(prefix: String, key: String, value: JSONValue?) -> JSONValue? {
        if Self.exactKeys.contains(prefix) && !key.isEmpty { return nil }
        return hub.receiveKV(key: prefix + key, value: value)
    }

    /// 同期エンジンに受け口を付け、サーバーへの読み書きの口を予定の側へ渡す。
    func attach(to engine: HomeSyncEngine, api: HomeSyncAPI) async {
        hub.connect(remote: HomeSyncAgendaRemote(engine: engine, api: api))
        for prefix in Self.prefixes {
            await engine.onKv(prefix: prefix) { [weak self] key, value, _ in
                guard let bridge = self else { return }
                if let back = await bridge.receive(prefix: prefix, key: key, value: value) {
                    await engine.putKv(prefix + key, back)
                }
            }
        }
    }

    /// 同期を止めたとき（端末の中だけで動くように戻す）。
    func detach() {
        hub.connect(remote: OfflineAgendaRemote())
    }
}

/// 予定の側から使う、家のサーバーへの口（同期と同じサーバー・同じ合言葉）。
/// - kv の読み書き: 同期の kv の表（書くのは同期エンジンに預け、つながらなければ後で送る）。
/// - 問題: `assignments` の表（`deleted != true`、`-for_date,-created` の順。今のアプリと同じ）。
/// - 予定づくり: AI 中継の `POST /ai/agenda`・`GET /ai/agenda/{job}`（AI の設定のアドレスと合言葉）。
struct HomeSyncAgendaRemote: AgendaRemote {
    let engine: HomeSyncEngine
    let api: HomeSyncAPI
    /// AI 中継の設定（使うたびに読む）。
    var aiSettings: @Sendable () -> AIServerSettings = { AISettingsStore.load() }
    /// AI 中継への送り口（テストでは差し替える）。
    var makeAITransport: @Sendable (AIServerSettings) -> any AITransport = {
        URLSessionAITransport.shared(rootCertificatePEM: $0.rootCertificatePEM)
    }

    var isConnected: Bool { true }

    /// 問題の開く・提出（同じサーバー・同じ合言葉。採点の依頼は AI 中継）。
    var assignmentServer: (any AssignmentServer)? {
        HomeSyncAssignmentServer(api: api, device: engine.device, aiSettings: aiSettings, makeAITransport: makeAITransport)
    }

    func getKV(_ key: String) async throws -> JSONValue? {
        guard let record = try await api.get("kv", HomeSyncRecordID.kv(key)),
              record["deleted"] != .bool(true) else { return nil }
        return SyncJSON.nonNull(record["data"])
    }

    func putKV(_ key: String, _ value: JSONValue) async throws {
        await engine.putKv(key, value)
    }

    func listAssignments() async throws -> [JSONValue] {
        let rows = try await api.list("assignments", filter: "deleted != true", sort: "-for_date,-created", limit: 200)
        return rows.map { JSONValue.object($0) }
    }

    func startAgendaJob(date: String, request: String) async throws -> String {
        let body = SyncJSON.encode(.object(["date": .string(date), "request": .string(request)]))
        let (status, json) = try await callAI("POST", "/ai/agenda", body: body)
        guard (200..<300).contains(status), let job = SyncJSON.string(json["job"]) else {
            throw AgendaServerError("予定づくりを始められませんでした(\(status))")
        }
        return job
    }

    func agendaJobStatus(_ job: String) async throws -> JSONValue {
        let (_, json) = try await callAI("GET", "/ai/agenda/\(HomeSyncClient.encodeQuery(job))", body: nil)
        return .object(json)
    }

    /// AI 中継へ1回送る（家の LAN と VPN の2つのアドレスを順に試す）。HTTP の状態と JSON の本文を返す。
    private func callAI(_ method: String, _ path: String, body: Data?) async throws -> (Int, JSONObject) {
        let settings = aiSettings()
        guard settings.hasAI else { throw AgendaServerError(HomeServerProblem.missing(["家のサーバーのアドレスか「AIの合言葉」"]).currentMessage) }
        let transport = makeAITransport(settings)
        let token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
        var lastError = AgendaServerError.notConnected
        for base in settings.bases(lastWorking: nil) {
            guard let url = URL(string: base + path) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 60
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = body
                request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
            do {
                let response = try await transport.send(request)
                return (response.statusCode, SyncJSON.decodeObject(response.body) ?? [:])
            } catch let error as URLError {
                // 証明書を断ったときも .cancelled になるので、本当の取り消しだけで止める（次のアドレスを試す）。
                if Task.isCancelled { throw CancellationError() }
                lastError = AgendaServerError(HomeServerProblem.from(urlErrorCode: error.code).currentMessage)
            }
        }
        throw lastError
    }
}
