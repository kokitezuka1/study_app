import Foundation

/// 学習マネージャー: 家のサーバーが作った予定（kv `agenda:{日付}`）を読み、チェックを付け（kv `agendaChecks:{日付}`）、
/// 作り直してもらう。今のアプリの AgendaService と同じキー・同じ決め方。
@MainActor
final class AgendaService {
    let store: AgendaKVStore
    var remote: AgendaRemote
    /// 今の時刻（テストで差し替える）。
    var now: () -> Date
    var calendar: Calendar

    private(set) var loading = false
    private(set) var lastError: String?
    /// 作り直しの進み具合（作っていなければ nil）。
    private(set) var generating: String?
    /// 作り直している途中の、書き終わった時間帯までの予定。
    private var previews: [String: Agenda] = [:]

    init(store: AgendaKVStore, remote: AgendaRemote = OfflineAgendaRemote(),
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.store = store
        self.remote = remote
        self.now = now
        self.calendar = calendar
    }

    var today: String { AgendaTime.dateKey(now(), calendar: calendar) }
    var tomorrow: String { AgendaTime.addDays(today, 1, calendar: calendar) }

    private func changed() { NotificationCenter.default.post(name: .agendaDataChanged, object: nil) }

    // MARK: 読む

    /// 隠した項目を除いた、その日の予定。
    func agenda(for date: String) -> Agenda? {
        if let p = previews[date] { return p }
        guard let base = fullAgenda(for: date) else { return nil }
        return base.withoutItems(Set(hidden(date).keys))
    }

    /// 隠した項目も含む、サーバーが作ったままの予定。
    func fullAgenda(for date: String) -> Agenda? {
        guard let raw = store.value("agenda:\(date)") else { return nil }
        // 今のアプリの箱は JSON の文字列で持っていた。どちらでも読む。
        if let s = raw.stringValue, let v = try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) {
            return Agenda(json: v)
        }
        return Agenda(json: raw)
    }

    func checks(_ date: String) -> [String: String] { store.value("agendaChecks:\(date)")?.stringMap ?? [:] }
    func unchecks(_ date: String) -> [String: String] { store.value("agendaUnchecks:\(date)")?.stringMap ?? [:] }
    func hidden(_ date: String) -> [String: String] { store.value("agendaHidden:\(date)")?.stringMap ?? [:] }
    func unhidden(_ date: String) -> [String: String] { store.value("agendaUnhidden:\(date)")?.stringMap ?? [:] }

    func isChecked(_ date: String, _ itemId: String) -> Bool { checks(date)[itemId] != nil }
    func isHidden(_ date: String, _ itemId: String) -> Bool { hidden(date)[itemId] != nil }

    /// 予定を作った後に日記（前日・今日）が書き足されたか（kv `diaryStatus` {date, updatedAt}）。
    func diaryChanged(since date: String) -> Bool {
        guard let agenda = agenda(for: date), let status = store.value("diaryStatus"),
              status["date"]?.stringValue == date else { return false }
        let updated = status["updatedAt"]?.int ?? 0
        // 古い予定（日記の時刻を持っていない）では知らせない。
        return agenda.diaryUpdatedAt > 0 && updated > agenda.diaryUpdatedAt + 1000
    }

    // MARK: 付ける・外す・隠す

    private func save(_ date: String, checked: [String: String], unchecked: [String: String],
                      hidden h: [String: String], unhidden uh: [String: String]) {
        store.set(.from(checked), for: "agendaChecks:\(date)")
        store.set(.from(unchecked), for: "agendaUnchecks:\(date)")
        store.set(.from(h), for: "agendaHidden:\(date)")
        store.set(.from(uh), for: "agendaUnhidden:\(date)")
    }

    /// サーバーへ送る形（`{checked, unchecked?, hidden?, unhidden?}`）。
    func checksPayload(_ date: String) -> JSONValue {
        var o: [String: JSONValue] = ["checked": .from(checks(date))]
        if !unchecks(date).isEmpty { o["unchecked"] = .from(unchecks(date)) }
        if !hidden(date).isEmpty { o["hidden"] = .from(hidden(date)) }
        if !unhidden(date).isEmpty { o["unhidden"] = .from(unhidden(date)) }
        return .object(o)
    }

    private func push(_ date: String) {
        let payload = checksPayload(date)
        let remote = self.remote
        guard remote.isConnected else { return }
        Task { try? await remote.putKV("agendaChecks:\(date)", payload) }
    }

    func toggle(_ date: String, _ itemId: String) {
        var c = checks(date)
        var u = unchecks(date)
        let stamp = AgendaTime.localISO(now(), calendar: calendar)
        if c.removeValue(forKey: itemId) == nil {
            c[itemId] = stamp
        } else {
            // 外した記録を残す（別の端末の古い「付けた」で戻らないように）。
            u[itemId] = stamp
        }
        save(date, checked: c, unchecked: u, hidden: hidden(date), unhidden: unhidden(date))
        push(date)
        changed()
    }

    /// 付いている / 付いていないのどちらかにする（2回実行しても同じ）。
    func setChecked(_ date: String, _ itemId: String, _ checked: Bool) {
        if isChecked(date, itemId) == checked { return }
        toggle(date, itemId)
    }

    /// 項目を「削除」して隠す（サーバーの予定は消さない）。
    func hide(_ date: String, _ itemId: String) {
        var h = hidden(date)
        var uh = unhidden(date)
        h[itemId] = AgendaTime.localISO(now(), calendar: calendar)
        uh.removeValue(forKey: itemId)
        save(date, checked: checks(date), unchecked: unchecks(date), hidden: h, unhidden: uh)
        push(date)
        changed()
    }

    /// 隠した項目を戻す（元に戻す）。
    func unhide(_ date: String, _ itemId: String) {
        var h = hidden(date)
        var uh = unhidden(date)
        h.removeValue(forKey: itemId)
        uh[itemId] = AgendaTime.localISO(now(), calendar: calendar)
        save(date, checked: checks(date), unchecked: unchecks(date), hidden: h, unhidden: uh)
        push(date)
        changed()
    }

    // MARK: サーバーから届いたもの

    /// kv `agenda:{日付}` が届いた（nil は消えた）。
    func receiveAgenda(date: String, value: JSONValue?) {
        if let value, Agenda(json: value) != nil {
            store.set(value, for: "agenda:\(date)")
        } else {
            store.set(nil, for: "agenda:\(date)")
        }
        changed()
    }

    func receiveDiaryStatus(_ value: JSONValue?) {
        store.set(value ?? .object([:]), for: "diaryStatus")
        changed()
    }

    /// kv `agendaChecks:{日付}` が届いた。項目ごとに合わせ、手元にしか無い変更があれば true（送り返す）。
    @discardableResult
    func receiveChecks(date: String, value: JSONValue?) -> Bool {
        let rc = value?["checked"]?.stringMap ?? [:]
        let ru = value?["unchecked"]?.stringMap ?? [:]
        let rh = value?["hidden"]?.stringMap ?? [:]
        let ruh = value?["unhidden"]?.stringMap ?? [:]
        let merged = CheckMerge.merge(localChecked: checks(date), localUnchecked: unchecks(date),
                                      remoteChecked: rc, remoteUnchecked: ru)
        // 隠した項目も、付ける・外すと同じ決め方（新しい時刻の方が勝つ）。
        let mergedHidden = CheckMerge.merge(localChecked: hidden(date), localUnchecked: unhidden(date),
                                            remoteChecked: rh, remoteUnchecked: ruh)
        save(date, checked: merged.checked, unchecked: merged.unchecked,
             hidden: mergedHidden.checked, unhidden: mergedHidden.unchecked)
        changed()
        return CheckMerge.differs(merged.checked, rc) || merged.unchecked.count != ru.count
            || CheckMerge.differs(mergedHidden.checked, rh) || mergedHidden.unchecked.count != ruh.count
    }

    // MARK: サーバーに聞く

    /// サーバーから最新の予定とチェックを読む。
    func refresh(_ date: String) async {
        loading = true
        changed()
        defer {
            loading = false
            changed()
        }
        do {
            guard remote.isConnected else { throw AgendaServerError.notConnected }
            if let data = try await remote.getKV("agenda:\(date)"), data.objectValue != nil {
                receiveAgenda(date: date, value: data)
            }
            if let c = try await remote.getKV("agendaChecks:\(date)"), c.objectValue != nil {
                if receiveChecks(date: date, value: c) { push(date) }
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 家のサーバーの学習マネージャーに、予定を作り直してもらう（数分かかる）。
    func regenerate(_ date: String, request: String = "",
                    pollNanoseconds: UInt64 = 3_000_000_000, timeout: TimeInterval = 30 * 60) async throws {
        if generating != nil { return }
        generating = "送っています…"
        lastError = nil
        changed()
        defer {
            previews.removeValue(forKey: date)
            generating = nil
            changed()
        }
        let job = try await remote.startAgendaJob(date: date, request: request)
        let deadline = now().addingTimeInterval(timeout)
        var shown = false
        while now() < deadline {
            try await Task.sleep(nanoseconds: pollNanoseconds)
            let status = try await remote.agendaJobStatus(job)
            let state = status["state"]?.stringValue
            if let stage = status["stage"]?.stringValue { generating = stage }
            changed()
            // 書き終わった時間帯から先に見せる。
            if !shown, let partial = status["partial"], let preview = Agenda(json: partial), !preview.blocks.isEmpty {
                previews[date] = preview
                changed()
            }
            // 予定そのものができたら先に出す（問題ノートは後から届く）。
            if status["planReady"]?.boolValue == true, !shown {
                shown = true
                previews.removeValue(forKey: date)
                await refresh(date)
            }
            if state == "done" {
                await refresh(date)
                return
            }
            if state == "error" || state == "missing" {
                throw AgendaServerError("予定を作れませんでした: \(status["error"]?.plainText ?? "")")
            }
        }
        throw AgendaServerError("時間内に予定ができませんでした")
    }
}
