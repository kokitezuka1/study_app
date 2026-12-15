#!/usr/bin/env python3
"""学習マネージャー: 今日の予定(時間帯ごとのタスク)を作り、PocketBase に置く。

成績・課題の提出日・小テスト・時間割(Googleカレンダー)・Study Record・
アプリでの勉強記録をもとに、Claude が「朝(登校前)」「何限の内職」「帰宅後」
などの時間帯ごとに、何を何分やるかを決める。データのある教材(Vault の *.ocr.md)
から問題を作る項目は、問題ノート(assignments)も作ってその項目からノートを開けるようにする。

結果は kv `agenda:{YYYY-MM-DD}` に置く(契約は ~/SERVER.md 3.2)。
毎朝のタイマー(--source morning)と、アプリの「作り直す」(bridge.py の /ai/agenda)から動かす。

安全のため、Claude にはファイルを読む道具を渡さない(必要な情報はこのスクリプトが選んで渡す)。
カレンダーは読み取りの道具だけを許す。Classroom やメールの本文に紛れた指示で、
予定を書き換えたりファイルを読んだりできないようにするため。
"""

from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import review_cycle  # noqa: E402

HOME = os.path.expanduser("~")
VAULT = os.path.join(HOME, "morning-routine", "obsidian-vault")
ROUTINE_OUT = os.path.join(HOME, "morning-routine", "output")
MIGRATION = os.path.join(HOME, "printnote-sync", "pb_migrations",
                         "1790950000_printnote_home_sync.js")
PB = os.environ.get("PRINTNOTE_PB", "http://127.0.0.1:8090")
CLAUDE_BIN = os.environ.get("CLAUDE_BIN", "claude")
CLAUDE_MODEL = os.environ.get("CLAUDE_MODEL", "opus")
# 予定づくりの時間は、ほぼ書き出すJSONの長さで決まる(opus と sonnet で同じだった)ので、質のよい opus。
AGENDA_MODEL = os.environ.get("AGENDA_MODEL", "opus")
# カレンダーを読むだけの呼び出しは sonnet。
CAL_MODEL = os.environ.get("AGENDA_CAL_MODEL", "sonnet")
PROBLEM_MODEL = os.environ.get("AGENDA_PROBLEM_MODEL", "sonnet")
JST = dt.timezone(dt.timedelta(hours=9))
WEEKDAYS = "月火水木金土日"

CAL = "mcp__claude_ai_Google_Calendar__"
CALENDAR_READ_TOOLS = [f"{CAL}list_events", f"{CAL}search_events",
                       f"{CAL}get_event", f"{CAL}list_calendars"]
DENIED_TOOLS = ["Bash", "Write", "Edit", "Read", "Glob", "Grep", "WebFetch",
                "WebSearch", "NotebookEdit", "Task", f"{CAL}create_event",
                f"{CAL}update_event", f"{CAL}delete_event",
                f"{CAL}respond_to_event"]

MAX_PROBLEM_SETS = 3


# ---------------------------------------------------------------- 小道具

def status(path: str | None, **fields) -> None:
    if not path:
        return
    fields["at"] = time.time()
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(fields, f, ensure_ascii=False)
    os.replace(tmp, path)


def read_text(path: str, limit: int) -> str:
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return ""
    return text if len(text) <= limit else text[:limit] + "\n…(以下略)"


def section(text: str, start: str, end_prefix: str = "\n## ", limit: int = 8000) -> str:
    i = text.find(start)
    if i < 0:
        return ""
    j = text.find(end_prefix, i + len(start))
    part = text[i: j if j > 0 else len(text)]
    return part[:limit]


def record_id(name: str) -> str:
    return hashlib.sha1(name.encode()).hexdigest()[:15]


def sync_key() -> str:
    with open(MIGRATION) as f:
        m = re.search(r'const key = "([^"]+)"', f.read())
    if not m:
        raise RuntimeError("同期の合言葉が見つかりません")
    return m.group(1)


class PocketBase:
    def __init__(self) -> None:
        self.key = sync_key()

    def _call(self, method: str, path: str, body: dict | None = None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(PB + path, data=data, method=method)
        req.add_header("X-Printnote-Key", self.key)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.status, json.loads(r.read() or b"{}")
        except urllib.error.HTTPError as e:
            return e.code, {}

    def list(self, collection: str, filt: str = "", sort: str = "-updated",
             per_page: int = 200) -> list[dict]:
        q = {"perPage": str(per_page), "sort": sort, "skipTotal": "1"}
        if filt:
            q["filter"] = filt
        code, data = self._call(
            "GET", f"/api/collections/{collection}/records?{urllib.parse.urlencode(q)}")
        return data.get("items", []) if code == 200 else []

    def get(self, collection: str, rid: str) -> dict | None:
        code, data = self._call("GET", f"/api/collections/{collection}/records/{rid}")
        return data if code == 200 else None

    def upsert(self, collection: str, rid: str, fields: dict) -> None:
        code, _ = self._call("PATCH", f"/api/collections/{collection}/records/{rid}", fields)
        if code == 404:
            code, _ = self._call("POST", f"/api/collections/{collection}/records",
                                 {"id": rid, **fields})
        if code not in (200, 204):
            raise RuntimeError(f"PocketBase {collection} の書き込みに失敗しました({code})")

    def kv(self, key: str) -> dict | None:
        row = self.get("kv", record_id("k:" + key))
        if not row or row.get("deleted"):
            return None
        data = row.get("data")
        return data if isinstance(data, dict) else None

    def put_kv(self, key: str, data: dict) -> None:
        self.upsert("kv", record_id("k:" + key), {
            "key": key, "data": data, "deleted": False, "device": "server",
            "edited": int(time.time() * 1000),
        })


def run_claude(prompt: str, tools: list[str] | None, timeout: int = 900,
               model: str | None = None) -> str:
    args = [CLAUDE_BIN, "-p", prompt, "--model", model or CLAUDE_MODEL,
            "--output-format", "json", "--max-turns", "12" if tools else "2",
            "--disallowedTools", " ".join(DENIED_TOOLS)]
    if tools:
        args += ["--allowedTools", " ".join(["ToolSearch", *tools])]
    proc = subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                          cwd="/tmp")
    if proc.returncode != 0:
        raise RuntimeError(f"Claude が失敗しました: {(proc.stderr or proc.stdout)[-400:]}")
    try:
        return str(json.loads(proc.stdout).get("result") or "")
    except json.JSONDecodeError:
        return proc.stdout


def run_claude_stream(prompt: str, tools: list[str] | None, timeout: int = 900,
                      model: str | None = None, on_text=None) -> str:
    """run_claude と同じだが、書かれていく途中の文章を on_text(それまでの全文) で渡す(2秒ごと)。"""
    args = [CLAUDE_BIN, "-p", prompt, "--model", model or CLAUDE_MODEL,
            "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--max-turns", "12" if tools else "2",
            "--disallowedTools", " ".join(DENIED_TOOLS)]
    if tools:
        args += ["--allowedTools", " ".join(["ToolSearch", *tools])]
    proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, cwd="/tmp")
    timer = threading.Timer(timeout, proc.kill)
    timer.start()
    text, result, last = "", None, 0.0
    try:
        assert proc.stdout
        for raw in proc.stdout:
            if not raw.startswith("{"):
                continue
            try:
                event = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if event.get("type") == "stream_event":
                ev = event.get("event") or {}
                delta = ev.get("delta") or {}
                if ev.get("type") == "content_block_start":
                    text = ""  # 道具を使ったあとの新しい文章から数え直す
                if delta.get("type") == "text_delta":
                    text += delta.get("text") or ""
                    if on_text and time.monotonic() - last > 2:
                        last = time.monotonic()
                        try:
                            on_text(text)
                        except Exception as error:  # noqa: BLE001 - 途中表示の失敗では止めない
                            print(f"partial failed: {error}", file=sys.stderr)
            elif event.get("type") == "result":
                if event.get("is_error"):
                    raise RuntimeError(f"Claude が失敗しました: {str(event.get('result'))[-400:]}")
                result = str(event.get("result") or "")
        proc.wait(timeout=10)
    finally:
        timer.cancel()
        if proc.poll() is None:
            proc.kill()
    if result is None:
        err = proc.stderr.read()[-400:] if proc.stderr else ""
        raise RuntimeError(f"Claude が失敗しました: {err}")
    return result


def partial_agenda(text: str) -> dict:
    """書きかけの予定のJSONから、書き終わった時間帯(blocks)と方針だけを取り出す。"""
    out: dict = {}
    m = re.search(r'"summary"\s*:\s*"((?:[^"\\]|\\.)*)"', text)
    if m:
        try:
            out["summary"] = json.loads('"' + m.group(1) + '"')
        except json.JSONDecodeError:
            pass
    start = text.find('"blocks"')
    if start < 0:
        return out
    i = text.find("[", start)
    if i < 0:
        return out
    decoder = json.JSONDecoder()
    blocks, i = [], i + 1
    while True:
        while i < len(text) and text[i] in " \t\r\n,":
            i += 1
        if i >= len(text) or text[i] != "{":
            break
        try:
            block, i = decoder.raw_decode(text, i)
        except json.JSONDecodeError:
            break
        if isinstance(block, dict):
            blocks.append(block)
    out["blocks"] = blocks
    return out


def parse_json(text: str) -> dict:
    """答えの中のJSON(オブジェクト)を読む。いくつかに分かれていたら、リストの中身をまとめる。"""
    decoder = json.JSONDecoder()
    found: list[dict] = []
    i = text.find("{")
    while i >= 0:
        try:
            obj, end = decoder.raw_decode(text, i)
        except json.JSONDecodeError:
            i = text.find("{", i + 1)
            continue
        if isinstance(obj, dict):
            found.append(obj)
        i = text.find("{", end)
    if not found:
        raise RuntimeError("Claude の答えにJSONがありませんでした")
    merged = max(found, key=len)
    for other in found:
        if other is merged:
            continue
        for k, v in other.items():
            if isinstance(v, list) and isinstance(merged.get(k), list):
                merged[k] = merged[k] + v
    return merged


# ---------------------------------------------------------------- 材料集め

def study_record_path(d: dt.date) -> str:
    return os.path.join(VAULT, "School", "Study Record", d.strftime("%Y.%m.%d") + ".md")


def study_records(today: dt.date, days: int = 3) -> str:
    out = []
    for i in range(days, 0, -1):
        d = today - dt.timedelta(days=i - 1)
        # 前日の分(今日の学習プランの告知がある)は詳しく読む。
        text = read_text(study_record_path(d), 7000 if i == 2 else 4000)
        if text:
            out.append(f"--- {d.isoformat()} ---\n{text}")
        else:
            out.append(f"--- {d.isoformat()}: 見つからない ---")
    # アプリの勉強記録の書き出し(前日分)。
    app_log = read_text(os.path.join(VAULT, "School", "Study Record", "プリントノート",
                                     (today - dt.timedelta(days=1)).strftime("%Y.%m.%d") + ".md"), 3000)
    if app_log:
        out.append(f"--- 前日のアプリの記録 ---\n{app_log}")
    return "\n\n".join(out)


DIARY_DIR = os.path.join(VAULT, "Daily", "Diary")


def diary_path(d: dt.date) -> str:
    return os.path.join(DIARY_DIR, d.strftime("%Y.%m.%d") + ".md")


def diary_mtime(today: dt.date) -> float:
    """前日と今日の日記の、いちばん新しい更新時刻(無ければ 0)。"""
    times = [os.path.getmtime(p) for p in (diary_path(today - dt.timedelta(days=1)), diary_path(today))
             if os.path.exists(p)]
    return max(times, default=0.0)


def diaries(today: dt.date) -> tuple[str, list[str]]:
    """日記(Obsidian の Daily/Diary)の、本人が書いた部分。前日をいちばん詳しく、今日・おとといも。

    朝ルーチンが足す「AIレビュー」より後は、本人の言葉ではないので除く。
    読めた日付の一覧も返す(予定に「何を読んだか」を残すため)。
    """
    out, read = [], []
    for days_ago, label, limit in ((2, "おととい", 1500), (1, "前日", 6000), (0, "今日", 4000)):
        d = today - dt.timedelta(days=days_ago)
        text = read_text(diary_path(d), 20000)
        own = text.split("\n## AIレビュー")[0].strip()
        if own:
            out.append(f"--- {label} {d.isoformat()} の日記 ---\n{own[:limit]}")
            read.append(d.isoformat())
        else:
            out.append(f"--- {label} {d.isoformat()} の日記: 見つからない(まだ書かれていない) ---")
    memo = read_text(os.path.join(VAULT, "Daily", "近況メモ.md"), 2500).strip()
    if memo:
        out.append(f"--- 近況メモ ---\n{memo}")
    return "\n\n".join(out), read


CAL_CACHE = os.path.join(HOME, "printnote-ai", "calendar-cache.json")
CAL_MAX_AGE = 6 * 3600


def fetch_calendar(today: dt.date) -> str | None:
    """Googleカレンダーの予定を、別の(速い)呼び出しで読む。読めなければ None。

    今日は全部、明日から14日先までは時間割の授業以外(小テスト・考査・提出・部活・行事・個人の予定)だけ。
    短い行で書かせる(JSONで全件を書かせると、それだけで1分以上かかったため)。
    """
    end = today + dt.timedelta(days=14)
    prompt = f"""Googleカレンダー(読み取りの道具だけ使える。すべてのカレンダー)を調べ、次を1件1行で書いてください。
- {today.isoformat()}(今日)の予定はすべて
- {(today + dt.timedelta(days=1)).isoformat()} から {end.isoformat()} までは、ふだんの授業(時間割)以外の予定だけ
  (小テスト・考査・提出・部活・行事・模試・個人の予定)
書き方: 「YYYY-MM-DD HH:MM-HH:MM 件名(カレンダー名)」。終日は時刻を書かない。前置き・まとめは不要。
予定が無ければ「なし」とだけ書く。予定の作成・変更・削除・返信は絶対にしない。"""
    try:
        text = run_claude(prompt, CALENDAR_READ_TOOLS, timeout=300, model=CAL_MODEL).strip()
    except Exception as error:  # noqa: BLE001 - 本番の呼び出しで読ませる
        print(f"calendar prefetch failed: {error}", file=sys.stderr)
        return None
    lines = [ln.strip() for ln in text.splitlines() if re.match(r"^\s*[-・]?\s*\d{4}-\d{2}-\d{2}", ln)]
    if not lines and "なし" not in text:
        return None
    return "\n".join(lines) if lines else "(この期間の予定はカレンダーに無い)"


def calendar_for(today: dt.date, refresh: bool = False) -> str | None:
    """カレンダーの予定(6時間以内に読んだものがあれば、それを使う)。"""
    try:
        with open(CAL_CACHE, encoding="utf-8") as f:
            cache = json.load(f)
        if not refresh and cache.get("date") == today.isoformat() \
                and time.time() - float(cache.get("at") or 0) < CAL_MAX_AGE:
            return cache.get("text")
    except (OSError, json.JSONDecodeError):
        pass
    text = fetch_calendar(today)
    if text is not None:
        tmp = CAL_CACHE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"date": today.isoformat(), "at": time.time(), "text": text}, f, ensure_ascii=False)
        os.replace(tmp, CAL_CACHE)
    return text


def grades() -> str:
    parts = []
    tests = sorted(glob.glob(os.path.join(
        VAULT, "School", "成績・テスト結果", "定期テスト", "*", "成績まとめ.md")),
        key=os.path.getmtime, reverse=True)
    if tests:
        parts.append(f"--- {os.path.basename(os.path.dirname(tests[0]))} ---\n"
                     + read_text(tests[0], 5000))
    trend = os.path.join(VAULT, "School", "成績・テスト結果", "模試", "成績推移まとめ.md")
    if os.path.exists(trend):
        parts.append("--- 模試の成績推移 ---\n" + read_text(trend, 3000))
    return "\n\n".join(parts)


def materials(pb: "PocketBase | None" = None) -> list[dict]:
    """問題ノートを作れる教材(文字に起こしたもの)。成績・テストの答案と、カードにした本は除く。

    deck_job.py が決めた出し方(kv materialProfiles)があれば、手で解くのに向くもの
    (problems / both)だけにし、問題ノートの作り方(problem_style)を添える。
    """
    profiles, built = {}, set()
    if pb is not None:
        profiles = (pb.kv("materialProfiles") or {}).get("materials") or {}
        built = {d for d, e in (pb.kv("decks") or {}).items()
                 if isinstance(e, dict) and e.get("count")}
    try:
        import deck_job
        skip_dirs = deck_job.book_dirs()
    except Exception:  # noqa: BLE001
        skip_dirs = []
    out = []
    for path in sorted(glob.glob(os.path.join(VAULT, "School", "**", "*.ocr.md"),
                                 recursive=True)):
        rel = os.path.relpath(path, VAULT)
        if "成績・テスト結果" in rel or any(path.startswith(d + os.sep) for d in skip_dirs):
            continue
        prof = profiles.get(rel)
        if isinstance(prof, dict) and prof.get("use") not in ("problems", "both"):
            # カード向きでも、カードがまだできていなければ問題ノートの材料にする。
            if not (prof.get("use") == "cards" and prof.get("deck") not in built):
                continue
            prof = {**prof, "problem_style": "覚える内容の一問一答・穴埋め(カードができるまでの代わり)"}
        out.append({"id": f"m{len(out) + 1}", "path": path, "title": rel[:-len(".ocr.md")],
                    "chars": os.path.getsize(path),
                    "style": (prof or {}).get("problem_style", "") if isinstance(prof, dict) else ""})
    return out


def card_progress(pb: PocketBase) -> dict[str, dict]:
    """端末ごとのカードの覚え具合を、カードごとに新しいほうでまとめる。{デッキ: {カード: 状態}}"""
    out: dict[str, dict] = {}
    for row in pb.list("kv", 'key ~ "cardProgress:" && deleted != true', per_page=200):
        parts = str(row.get("key", "")).split(":")
        data = row.get("data") or {}
        if len(parts) < 3 or not isinstance(data.get("cards"), dict):
            continue
        merged = out.setdefault(parts[1], {})
        for cid, st in data["cards"].items():
            if isinstance(st, dict) and int(st.get("t", 0)) >= int(merged.get(cid, {}).get("t", 0)):
                merged[cid] = st
    return out


CAL_LINE = re.compile(r"^(\d{4}-\d{2}-\d{2})\b.*小テスト")


def calendar_test_ranges(calendar: str | None, today: dt.date) -> dict:
    """カレンダーの小テストの予定から、Vintage・ターゲットの範囲を読む(Claudeは使わない)。

    例「2026-10-26 【小テスト】英CⅡ ターゲット1900(1251-1350)+構文例文(051-060)／
    GE Vintage文法語法p.280-301+イディオムp.494-509」→ target No.1251-1350、vintage p.280-301 と p.494-509。
    今日より後で、いちばん近い日のものを使う。
    """
    out: dict[str, dict] = {}
    for line in (calendar or "").splitlines():
        m = CAL_LINE.match(line.strip())
        if not m or m.group(1) < today.isoformat():
            continue
        date = m.group(1)
        text = line.replace("‐", "-").replace("－", "-").replace("〜", "-").replace("～", "-")
        found: dict[str, dict] = {}
        t = re.search(r"ターゲット\s*1900\s*[(（]\s*(\d{1,4})\s*-\s*(\d{1,4})", text)
        if t:
            found["target"] = {"by": "no", "ranges": [[int(t.group(1)), int(t.group(2))]],
                               "label": "ターゲット小テスト"}
        v = re.search(r"Vintage(.*?)(?:[／/]|$)", text)
        if v:
            pages = [[int(a), int(b)] for a, b in re.findall(r"p\.?\s*(\d{1,3})\s*-\s*(\d{1,3})", v.group(1))]
            if pages:
                found["vintage"] = {"by": "page", "ranges": pages, "label": "Vintage小テスト"}
        for deck, r in found.items():
            if deck in out and out[deck]["date"] <= date:
                continue
            lo, hi = r["ranges"][0]
            out[deck] = {**r, "date": date, "from": lo, "to": hi, "source": "calendar"}
    return out


def sync_calendar_test_ranges(pb: PocketBase, calendar: str | None, today: dt.date) -> None:
    """カレンダーで分かった次の小テストの範囲を kv `testRanges` に入れる。
    本人がアプリで入れた範囲(source が calendar 以外)がまだ有効なら、そちらを優先して残す。"""
    found = calendar_test_ranges(calendar, today)
    if not found:
        return
    stored = pb.kv("testRanges") or {}
    changed = False
    for deck, r in found.items():
        old = stored.get(deck) if isinstance(stored.get(deck), dict) else None
        manual_active = (old is not None and old.get("source") != "calendar"
                         and str(old.get("date") or "9999") >= today.isoformat())
        if manual_active:
            continue
        if old and all(old.get(k) == r.get(k) for k in ("date", "by", "ranges")):
            continue
        stored[deck] = {**r, "updated": int(time.time() * 1000)}
        changed = True
    if changed:
        pb.put_kv("testRanges", stored)


def test_ranges(pb: PocketBase, today: dt.date) -> dict:
    """アプリで入れた「次のテストの範囲」(kv `testRanges`)。テストの日が過ぎたものは除く。"""
    out = {}
    for deck, r in (pb.kv("testRanges") or {}).items():
        if not isinstance(r, dict) or r.get("from") is None or r.get("to") is None:
            continue
        if str(r.get("date") or "9999") < today.isoformat():
            continue
        out[deck] = r
    return out


def test_range_line(pb: PocketBase, deck: str, entry: dict, r: dict, st: dict) -> str:
    """次のテストの範囲と、その中で覚えた枚数・まだの枚数。"""
    by = "page" if r.get("by") == "page" else "no"
    spans = [(int(a), int(b)) for a, b in (r.get("ranges") or [[r["from"], r["to"]]])]
    total = learned = fresh = 0
    for part in (entry.get("parts") or {}):
        for c in (pb.kv(f"deck:{deck}:{part}") or {}).get("cards") or []:
            key = c.get("page") if by == "page" else (int(c["no"]) if str(c.get("no", "")).isdigit() else None)
            if key is None or not any(lo <= int(key) <= hi for lo, hi in spans):
                continue
            total += 1
            s = st.get(c.get("id"))
            if not s:
                fresh += 1
            elif float(s.get("st", 0)) >= 7:
                learned += 1
    when = f"{r['date']} " if r.get("date") else ""
    name = r.get("label") or "次のテスト"
    span_text = "、".join(f"{lo}-{hi}" for lo, hi in spans)
    return (f"  次のテスト: {when}{name} 範囲 by=\"{by}\" {span_text}"
            f"(範囲内 {total}枚、覚えた{learned}・まだ{fresh}。範囲が複数なら、cards の項目を範囲ごとに分ける)")


def deck_list(pb: PocketBase, today: dt.date) -> tuple[str, dict]:
    """予定づくりに見せるデッキの一覧(覚えた数・今日の復習の数つき)。"""
    index = pb.kv("decks") or {}
    progress = card_progress(pb)
    ranges = test_ranges(pb, today)
    lines = []
    for deck, entry in sorted(index.items(), key=lambda e: (str(e[1].get("subject", "")), e[0])):
        if not isinstance(entry, dict):
            continue
        st = progress.get(deck, {})
        # アプリの FSRS の状態: st=安定度(日)、d=次に出す日、w=間違えた回数。
        learned = sum(1 for v in st.values() if float(v.get("st", 0)) >= 7)
        due = sum(1 for v in st.values() if (v.get("d") or "9999") <= today.isoformat())
        weak = sum(1 for v in st.values()
                   if int(v.get("w", 0)) >= 2 and float(v.get("st", 0)) < 21)
        if entry.get("mistakes"):
            # 間違えた問題のカードは、まだめくっていなくても次の日から今日の復習に入る。
            for part in (entry.get("parts") or {}):
                for c in (pb.kv(f"deck:{deck}:{part}") or {}).get("cards") or []:
                    if c.get("id") not in st and str(c.get("dueFrom") or "9999") <= today.isoformat():
                        due += 1
        parts = entry.get("parts") or {}
        if entry.get("mistakes"):
            span = "採点で×だった問題"
        elif entry.get("book") and any(isinstance(p, dict) and p.get("by") == "no"
                                       for p in parts.values()):
            nos = [p.get("noFrom") for p in parts.values() if isinstance(p, dict)] + \
                  [p.get("noTo") for p in parts.values() if isinstance(p, dict)]
            nos = [n for n in nos if n]
            span = f"見出し語番号 {min(nos)}-{max(nos)}(by=\"no\" で範囲を指定)" if nos else ""
        elif entry.get("book"):
            pages = sorted((p for p in parts.values() if isinstance(p, dict) and p.get("count")),
                           key=lambda p: p.get("from", 0))
            spans: list[list[int]] = []
            for p in pages:
                if spans and p["from"] <= spans[-1][1] + 1:
                    spans[-1][1] = max(spans[-1][1], p["to"])
                else:
                    spans.append([p["from"], p["to"]])
            nos = [p.get("noFrom") for p in pages if p.get("noFrom")] + \
                  [p.get("noTo") for p in pages if p.get("noTo")]
            span = "カードがある範囲 " + "、".join(f"p.{a}-{b}" for a, b in spans) + \
                   (f"(問題番号 {min(nos)}-{max(nos)})" if nos else "")
        else:
            secs = sorted({s for p in parts.values() if isinstance(p, dict) for s in p.get("sections", [])})
            span = f"{len(parts)}部分" + (f"(見出し: {'、'.join(secs[:6])})" if secs else "")
        lines.append(f"- {deck}: [{entry.get('subject', '')}] {entry.get('title', '')}"
                     f"(形: {entry.get('style', '')}、{entry.get('count', 0)}枚、{span}。"
                     f"覚えた{learned}・今日の復習{due}・苦手{weak})")
        if deck in ranges:
            lines.append(test_range_line(pb, deck, entry, ranges[deck], st))
    return "\n".join(lines), index


def app_context(pb: PocketBase, today: dt.date) -> dict:
    notes = []
    for row in pb.list("notes", 'deleted != true', per_page=300):
        meta = row.get("meta") or {}
        if not isinstance(meta, dict) or meta.get("trashed"):
            continue
        notes.append({"note_id": row.get("note_id"), "title": meta.get("title", ""),
                      "subject": meta.get("subject", ""), "folder": meta.get("group", "")})
    assignments = []
    for row in pb.list("assignments", 'deleted != true', sort="-for_date", per_page=60):
        result = row.get("result") or {}
        assignments.append({
            "assignment_id": row.get("assignment_id"), "title": row.get("title"),
            "subject": row.get("subject"), "kind": row.get("kind"),
            "for_date": row.get("for_date"), "due": row.get("due"),
            "status": row.get("status"),
            "score": f"{result.get('score')}/{result.get('total')}" if result else "",
            "weak_tags": result.get("weak_tags", []) if result else [],
        })
    since = (today - dt.timedelta(days=7)).isoformat()
    logs = []
    for row in pb.list("kv", f'key ~ "studyLog:" && updated >= "{since}"', per_page=100):
        logs.append({"key": row.get("key"), "data": row.get("data")})
    yesterday = (today - dt.timedelta(days=1)).isoformat()
    return {
        "notes": notes[:250],
        "assignments": assignments,
        "studyLogs": logs,
        "yesterdayAgenda": pb.kv(f"agenda:{yesterday}"),
        "yesterdayChecks": pb.kv(f"agendaChecks:{yesterday}"),
        "todayChecks": pb.kv(f"agendaChecks:{today.isoformat()}"),
    }


# ---------------------------------------------------------------- 予定づくり

SCHEMA = """{
  "summary": "今日の方針(2〜3文。何を優先するか、その理由)",
  "blocks": [
    {
      "id": "b1",
      "slot": "朝(登校前)",            // 例: 朝(登校前) / 通学中 / 1限 総合数学(内職) / 昼休み / 放課後 / 帰宅後 / 夜
      "start": "06:30", "end": "07:20", // 分からなければ ""
      "kind": "morning",               // morning|commute|class|break|after_school|home|night
      "items": [
        {
          "id": "b1-1",
          "subject": "英語",
          "task": "具体的にやること(教材・範囲・やり方。40字以内)",
          "minutes": 20,
          "reason": "なぜ今か(20字以内)",
          // ここから下は、当てはまるときだけ書く(無ければ項目ごと省く)
          "due": "YYYY-MM-DD",
          "note_id": "関係する既存ノートの note_id(下の一覧にあるときだけ)",
          "assignment_id": "既存の問題(下の一覧)を解くときはその assignment_id",
          "problems": {"material": "m3", "range": "範囲", "count": 10},  // 手で解く教材から問題ノートを作るとき
          "cards": {"deck": "vintage", "by": "no", "from": 521, "to": 560}  // カードで覚えるとき
        }
      ]
    }
  ],
  "deadlines": [ {"date": "YYYY-MM-DD", "title": "提出物・小テスト・考査", "subject": "教科"} ],  // 近い順に6件まで
  "untilTest": { "title": "次の大きなテスト", "date": "YYYY-MM-DD",
                 "days": [ {"date": "YYYY-MM-DD", "focus": "その日の重点(15字以内)"} ] },  // days は7日まで
  "notes": "注意すること(部活・行事・体調など)",
  "diary": {
    "mood": "前日の気分(日記に書かれていれば。例 \\"3/5\\")。無ければ \\"\\"",
    "health": "体調・疲れ・睡眠(日記に書かれていれば一言で)。無ければ \\"\\"",
    "wishes": ["日記に書かれた、今日やりたいこと・明日やること"],
    "events": ["日記・カレンダーにある今日の予定(時刻があれば添える)"],
    "adjust": "それらをふまえて、今日の量・難しさ・順番をどう決めたか(1〜2文)"
  }
}"""


PACE_PLAN = os.path.join(VAULT, "School", "学習ペース計画.md")


def pace_history(pb: PocketBase, today: dt.date, days: int = 21) -> str:
    """これまでの予定のうち、世界史(スタサプ)の項目と、やったかどうか(チェック)。"""
    lines = []
    for back in range(days, 0, -1):
        day = (today - dt.timedelta(days=back)).isoformat()
        agenda = pb.kv(f"agenda:{day}") or {}
        checked = ((pb.kv(f"agendaChecks:{day}") or {}).get("checked") or {})
        for block in agenda.get("blocks") or []:
            for item in block.get("items") or []:
                task = str(item.get("task") or "")
                if item.get("subject") == "世界史" or "スタサプ" in task:
                    mark = "✓" if item.get("id") in checked else "未"
                    lines.append(f"- {day} [{mark}] {item.get('subject', '')}: {task}")
    return "\n".join(lines) or "(まだない)"


def with_duet_items(pb: PocketBase, today: dt.date, agenda: dict) -> dict:
    """Duet(コネクタ)が足した項目を、作り直した予定にも入れ直す。失敗しても予定はそのまま出す。"""
    try:
        import notes_connector  # noqa: PLC0415
        return notes_connector.merge_duet_items(pb, today.isoformat(), agenda)
    except Exception as error:  # noqa: BLE001
        print(f"duet items merge failed: {error}", file=sys.stderr)
        return agenda


def build_prompt(today: dt.date, now: dt.datetime, request: str, source: str,
                 pb_ctx: dict, mats: list[dict], review: dict | None = None,
                 decks: str = "", calendar: str | None = None, pace: str = "") -> str:
    combined = read_text(os.path.join(ROUTINE_OUT, "combined-input.txt"), 60000)
    profile = section(combined, "# 生徒プロフィール", "\n# ", 3000)
    classroom = section(combined, "## RAW: Classroom ToDo", "\n## RAW", 9000)
    sapuri = read_text(os.path.join(ROUTINE_OUT, "studysapuri.txt"), 3000)
    studyplus = read_text(os.path.join(ROUTINE_OUT, "studyplus.txt"), 1500)
    timetable = read_text(os.path.join(ROUTINE_OUT, "timetable-result.md"), 2500)
    mat_list = "\n".join(f"- {m['id']}: {m['title']} ({m['chars'] // 1000}k字)"
                         + (f" — 作り方: {m['style']}" if m.get("style") else "") for m in mats)
    later = source == "app" and now.hour >= 9
    diary_text, _ = diaries(today)
    return f"""あなたは高校2年生の学習マネージャーです。今日 {today.isoformat()}({WEEKDAYS[today.weekday()]})の
過ごし方を、時間帯ごとに細かく決めてください。問題を出すことが目的ではなく、成績・課題の提出日・
小テスト・考査・部活などの状況をふまえて「朝起きたら何をするか」「何限の授業中の内職で何をするか」
「帰宅後に何をするか」を、本人がそのまま動けるレベルで管理するのが役割です。

## 役割分担
- Study Record(朝ルーチン)の「明日の学習プラン」は、どの課題をやるかの大まかな告知。前日の Study Record に
  書かれた今日の分を土台にし、それを時間帯ごとの具体的な作業(教材・範囲・やり方・分数)に落とし込むのが、あなたの役割。
  告知にないものを足すのは、提出日・小テスト・前日にできなかったことなど、理由があるときだけにする。

## いちばん大事なこと: 日記と連動する
本人は毎日 Obsidian に日記を書いている。予定は、日記と Study Record を必ず読んでから作る。
- 下の「日記」と「Study Record」を最初に読み、次をつかむ:
  前日の気分(5段階)・体調・疲れ・睡眠、前日にやったこと・できなかったこと、「明日やること」(=今日やりたいこと)、
  日記に書かれた今日の予定(外出・部活・用事・人と会う など)。今日の日記に書き足しがあれば、それがいちばん新しい本人の意思。
- それらを総合して、今日の量・難しさ・順番・休憩を決める。
  - 気分が低い(1〜2)・体調が悪い・疲れ・寝不足のとき: 勉強の量をふだんの6〜7割にし、重い記述・新しい単元は避けて、
    カード・復習・短い項目を中心にする。休憩と早めの就寝(夜のブロックの最後)を予定に入れる。無理をさせない。
  - 気分がよく体調もよいとき: 重めの課題(記述・演習・提出物)を、集中しやすい朝や帰宅直後に置く。
  - 書かれていないことは決めつけない(「体調不明」なら、ふだんどおりの量にする)。
- 日記の「明日やること」・今日やりたいことは、勉強以外(練習・趣味・用事など)も含めて必ず予定に入れる
  (勉強以外は subject を「生活」「音楽」などにした項目でよい。できないときは、その理由を notes に書く)。
- 日記・カレンダーにある予定の時間は空けておき、その前後の移動・準備も考える。
- summary の最初の1文で、日記から読み取ったこと(気分・体調・やりたいこと)と、それをどう反映したかを書く。
  diary の欄にも同じことをまとめる。日記が見つからないときは、その旨を diary.adjust と notes に書く。

## 手順
{"1. 下の「Googleカレンダー」の材料(今日〜14日先の予定。読み取り済み)で、今日の予定(授業の時間割・小テスト・提出・部活・行事)と、" + chr(10) + "   これからの小テスト・考査・提出をつかむ。" if calendar is not None else "1. Googleカレンダー(読み取りの道具だけ使える)で、今日の予定(授業の時間割・小テスト・提出・部活・行事)と、" + chr(10) + "   今日から14日先までの小テスト・考査・提出の予定を調べる。予定の作成・変更・削除は絶対にしない。"}
2. 日記の内容(気分・体調・やりたいこと・予定)を土台に、Study Record の告知・提出日が近いもの・小テスト・弱点・前日にできなかったことを優先して計画する。
3. 内職は、体育・実技・小テストがある授業・内職できない授業では入れない。授業ごとに「内職で何をするか」を決める。
4. 教材は、その特性に合った出し方で練習させる。
   - 覚えるもの(英文法・語法の問題集、英単語、世界史・地理などの用語、古文単語・助動詞、漢字など)は、
     下の「カードのデッキ」から items の cards で出す。deck にデッキID、範囲は by で指定する:
     by="no"(本の問題番号 from〜to。Vintage の小テスト「→ 538」のような番号はこれ) / by="page"(印刷のページ from〜to) /
     by="part"(部分の番号 from〜to、0から) / by="due"(そのデッキの今日の復習だけ。from・to は 0) / by="weak"(苦手なカードだけ)。
     カードは1枚20〜40秒の目安。通学中・休み時間・内職などのすき間時間に向く。今日の復習が多いデッキは by="due" を入れる。
     「次のテスト」が書かれたデッキ(Vintage・ターゲットの小テストなど)は、テストの日まで、新しく覚える範囲・
     1周する範囲をその範囲の中から出す(範囲の外の先のページ・番号には進まない)。まだのカードが残っていれば
     範囲の続きを、覚え終わりに近ければ範囲全体の1周や by="weak" を出す。テストの前日・当日は範囲全体を必ず1周させる。
     「次のテスト」が書かれていないデッキで、Study Record・カレンダーに小テストの範囲が書かれていれば、それに合わせる。
     「間違えた問題」のデッキ(採点で×だった問題)は、今日の復習があれば必ず by="due" で入れる。
   - 手で解くもの(計算・読解・記述)は、「問題ノートを作れる教材」から items の problems で出す
     (問題ノートを自動で作り、予定から開けるようにする。1日に{MAX_PROBLEM_SETS}つまで)。範囲が複数のファイルに
     またがるときは、material を ["m3", "m4"] のような配列にする。
   - 1つの項目に cards と problems の両方は入れない。
4b. 学校より少し先に進める(「学習ペース計画」に沿う):
   - 世界史探究は、学校の授業を受けない。講義はすべてスタディサプリで自宅で受ける(世界史の授業の時間は、内職で
     ウィニングコンパスなどの演習にあてる)。計画表の「目標の週」に合わせて、その週の講を1回15〜30分(1〜2チャプター)
     ずつ、ほぼ毎日入れる。task には必ず「スタサプ世界史 第18講 チャプター1〜2」のように講の番号を書く。
   - どこまで見たかは「世界史・スタサプのこれまで」(✓=やった)と、計画表の [x] から判断し、続きから出す。
     計画より遅れていれば休日に1回多く入れ、進んでいれば次の講へ進む。見た日には、同じ範囲のカード(福本プリント・
     ウィニングコンパスの束)を5〜10分入れる。11/9〜15 は計画どおり考査の復習を中心にする。
   - ほかの教科も、計画の順番で、その教科の授業の前日(または当日の朝)に予習を1つ入れ、授業を復習にする
     (化学基礎は最優先)。量は計画の「1日の量の目安」を基本に、日記の気分・体調で増減する。
5. 既存のノート・問題に関係する項目は note_id / assignment_id を入れる(一覧にあるものだけ。作り話をしない)。
{"6. いまは " + now.strftime("%H:%M") + " なので、これより前の時間帯は入れない。" if later else ""}
{f"7. 前に間違えた問題の復習ノートを作ってある(assignment_id={review['assignment_id']}、{review['count']}問、"
 f"教科: {'・'.join(review['subjects'])})。1問1〜2分の目安で、通学中やすき間時間などどこかに必ず1項目として入れ、"
 f"その項目の assignment_id にこのIDを入れる(problems は入れない)。" if review else ""}

## 本人からの要望
{request or "(特になし)"}

## 出力
次の形のJSONだけを出力する(前置き・コードブロック・コメントは不要)。
すぐ読めるよう簡潔に書く: 空の値("" や null や [])の項目は書かない。task は40字以内、reason は20字以内。
1つの時間帯の項目は多くても4つまでにし、似た項目はまとめる。
{SCHEMA}

## 材料: 日記(Obsidian の Daily/Diary。本人が書いた部分。いちばん大事)
{diary_text}

{"## 材料: Googleカレンダー(今日〜14日先)" + chr(10) + calendar + chr(10) + chr(10) if calendar is not None else ""}## 材料: 生徒プロフィール
{profile}

## 材料: Classroom の課題(提出日つき)
{classroom}

## 材料: 時間割の取り込み結果
{timetable}

## 材料: 学習ペース計画(School/学習ペース計画.md。シラバスより少し先を進める計画。本人が書き換えることがある)
{read_text(PACE_PLAN, 9000) or "(まだない)"}

## 材料: 世界史・スタサプのこれまで(過去3週間の予定と、やったか ✓/未)
{pace or "(まだない)"}

## 材料: 成績
{grades()}

## 材料: 最近の Study Record(必ず読む。前日からの引き継ぎ・今日の学習プランの告知を含む)
{study_records(today)}

## 材料: スタディサプリ / Studyplus
{sapuri}
{studyplus}

## 材料: アプリ(プリントノート)のノート一覧・問題・勉強記録・昨日の予定とチェック
{json.dumps(pb_ctx, ensure_ascii=False)[:30000]}

## カードのデッキ(覚えるもの)
{decks or "(まだ無い)"}

## 問題ノートを作れる教材(手で解くもの)
{mat_list}
"""


def make_problem_set(item: dict, mats: dict[str, dict], today: dt.date) -> dict:
    spec = item["problems"]
    ids = spec.get("material")
    ids = ids if isinstance(ids, list) else [ids]
    chosen = [mats[str(i)] for i in ids if str(i) in mats][:4]
    if not chosen:
        raise RuntimeError("教材が見つかりません")
    count = max(3, min(int(spec.get("count") or 10), 40))
    budget = 60000 // len(chosen)
    text = "\n\n".join(f"===== {m['title']} =====\n" + read_text(m["path"], budget)
                        for m in chosen)
    mat = {"title": "、".join(m["title"] for m in chosen)}
    styles = "。".join(m["style"] for m in chosen if m.get("style"))
    prompt = f"""次は教材「{mat['title']}」を文字に起こしたもの(スキャンの自動読み取りなので誤字を含む)です。
範囲「{spec.get('range', '')}」から、{count}問の問題と解答を作ってください。
- 教材が問題集(Vintage・ターゲットの確認テストなど)なら、その範囲の問題を、教材の問題番号を残してそのまま出題する
  (小テストは本の問題から出るため)。読み取りの誤字は文脈から直す。解答と解説も教材の解説から書く。
- 教材が問題集でなければ、書かれている内容だけを使って練習問題を作る。
- 手書きで解ける形(番号つき・書き込む欄・選択肢)にする。{f"{chr(10)}- 教材に合った作り方: {styles}" if styles else ""}
- 計算問題は途中式を書く余白として、問題のあとに空行を数行入れる。読解は本文(必要な部分)を載せてから設問を出す。
次のJSONだけを出力します:
{{"title": "問題ノートの名前(教科・教材・範囲が分かるもの)",
  "problems_markdown": "問題(Markdown。1問ごとに番号、解答欄として下線や空欄を入れる)",
  "answers_markdown": "解答と短い解説(Markdown、番号は問題と同じ)"}}

教材:
{text}
"""
    data = parse_json(run_claude(prompt, None, timeout=600, model=PROBLEM_MODEL))
    return {
        "title": str(data.get("title") or f"{item.get('subject', '')} {spec.get('range', '')}")[:120],
        "problems": str(data.get("problems_markdown") or ""),
        "answers": str(data.get("answers_markdown") or ""),
        "material": mat["title"],
        "range": str(spec.get("range") or ""),
    }


def clean_cards_spec(spec: dict) -> dict:
    by = str(spec.get("by") or "all")
    out = {"deck": str(spec["deck"]), "by": by if by in ("no", "page", "part", "due", "weak") else "all"}
    for k in ("from", "to"):
        try:
            out[k] = int(spec.get(k) or 0)
        except (TypeError, ValueError):
            out[k] = 0
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--date", default="")
    parser.add_argument("--request", default="")
    parser.add_argument("--source", default="morning", choices=["morning", "app"])
    parser.add_argument("--status", default="")
    args = parser.parse_args()

    now = dt.datetime.now(JST)
    today = dt.date.fromisoformat(args.date) if args.date else now.date()
    try:
        status(args.status, state="running", stage="材料を集めています")
        pool = concurrent.futures.ThreadPoolExecutor(max_workers=MAX_PROBLEM_SETS + 1)
        # カレンダーは、材料集めと同時に別の呼び出しで読んでおく(本番の呼び出しを1往復にするため)。
        # 朝の自動(source=morning)は読み直す。アプリからの作り直しは、6時間以内に読んだものを使う。
        calendar_future = pool.submit(calendar_for, today, args.source == "morning")
        pb = PocketBase()
        mats = materials(pb)
        decks, deck_index = deck_list(pb, today)
        try:
            review = review_cycle.prepare_review_note(pb, today, record_id)
        except Exception as error:  # noqa: BLE001 - 復習が作れなくても予定は作る
            print(f"review note failed: {error}", file=sys.stderr)
            review = None
        pb_ctx = app_context(pb, today)
        status(args.status, state="running", stage="カレンダーを読んでいます")
        calendar = calendar_future.result()
        # カレンダーの小テストの範囲(Vintage・ターゲット)を「次のテストの範囲」に入れ、デッキ一覧を作り直す。
        try:
            sync_calendar_test_ranges(pb, calendar, today)
            decks, deck_index = deck_list(pb, today)
        except Exception as error:  # noqa: BLE001 - 読めなくても予定は作る
            print(f"calendar test ranges failed: {error}", file=sys.stderr)
        try:
            pace = pace_history(pb, today)
        except Exception as error:  # noqa: BLE001 - 読めなくても予定は作る
            print(f"pace history failed: {error}", file=sys.stderr)
            pace = ""
        prompt = build_prompt(today, now, args.request.strip()[:1500], args.source,
                              pb_ctx, mats, review, decks, calendar, pace)
        status(args.status, state="running", stage="Claudeが今日の予定を考えています")
        started = time.monotonic()
        shown = [0]

        def on_text(text: str) -> None:
            part = partial_agenda(text)
            blocks = part.get("blocks") or []
            if len(blocks) > shown[0]:
                shown[0] = len(blocks)
                status(args.status, state="running",
                       stage=f"予定を書いています({len(blocks)}つ目の時間帯まで)",
                       partial={**part, "date": today.isoformat()})

        agenda = parse_json(run_claude_stream(
            prompt, None if calendar is not None else CALENDAR_READ_TOOLS,
            timeout=900, model=AGENDA_MODEL, on_text=on_text if args.status else None))
        print(f"plan {AGENDA_MODEL} in {time.monotonic() - started:.0f}s "
              f"(calendar {'prefetched' if calendar is not None else 'by tools'})", file=sys.stderr)
        if not isinstance(agenda.get("blocks"), list):
            raise RuntimeError("予定の形が正しくありません")

        by_id = {m["id"]: m for m in mats}
        jobs: list[tuple[dict, int]] = []
        for block in agenda["blocks"]:
            for item in block.get("items") or []:
                cards = item.get("cards")
                if isinstance(cards, dict):
                    item.pop("problems", None)
                    if cards.get("deck") not in deck_index:
                        item.pop("cards", None)
                    else:
                        item["cards"] = clean_cards_spec(cards)
                    continue
                item.pop("cards", None)
                spec = item.get("problems")
                if not isinstance(spec, dict) or len(jobs) >= MAX_PROBLEM_SETS:
                    item.pop("problems", None)
                    continue
                jobs.append((item, len(jobs) + 1))
                item["problemsPending"] = True

        _, diary_read = diaries(today)
        diary = agenda.get("diary") if isinstance(agenda.get("diary"), dict) else {}
        diary["read"] = diary_read
        diary["studyRecords"] = [
            (today - dt.timedelta(days=i)).isoformat() for i in (1, 0)
            if os.path.exists(study_record_path(today - dt.timedelta(days=i)))]
        agenda["diary"] = diary
        agenda["diaryUpdatedAt"] = int(diary_mtime(today) * 1000)
        agenda.update({"date": today.isoformat(), "source": args.source,
                       "generatedAt": now.isoformat(timespec="seconds"),
                       "request": args.request.strip()[:300]})
        # 予定そのものは先に出す(問題ノートは後から足す)。
        pb.put_kv(f"agenda:{today.isoformat()}", with_duet_items(pb, today, agenda))
        if jobs:
            status(args.status, state="running", planReady=True,
                   stage=f"予定ができました。問題ノートを作っています({len(jobs)}つ)")

        def make(job: tuple[dict, int]) -> None:
            item, n = job
            try:
                content = make_problem_set(item, by_id, today)
            except Exception as error:  # noqa: BLE001 - 予定そのものは出す
                item["problemError"] = str(error)[:200]
                item.pop("problems", None)
                return
            aid = f"{today.isoformat()}_agenda_{n}"
            pb.upsert("assignments", record_id("a:" + aid), {
                "assignment_id": aid, "kind": "daily",
                "subject": item.get("subject", ""), "title": content["title"],
                "for_date": today.isoformat(), "due": item.get("due", ""),
                "source": {"agenda": today.isoformat(), "material": content["material"],
                           "ranges": [content["range"]]},
                "status": "new",
                "content": {"problems_markdown": content["problems"],
                            "answers_markdown": content["answers"]},
                "deleted": False, "device": "server",
                "edited": int(time.time() * 1000),
            })
            item["assignment_id"] = aid
            item["problems"] = {"material": content["material"], "range": content["range"]}

        # 問題ノートは同時に作る。
        list(pool.map(make, jobs))
        pool.shutdown(wait=False)
        for item, _ in jobs:
            item.pop("problemsPending", None)

        pb.put_kv(f"agenda:{today.isoformat()}", with_duet_items(pb, today, agenda))
        status(args.status, state="done", stage="できあがりました", date=today.isoformat())
        return 0
    except Exception as error:  # noqa: BLE001
        status(args.status, state="error", stage="失敗しました", error=str(error)[:500])
        print(f"agenda failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
