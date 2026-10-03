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
import datetime as dt
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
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


def run_claude(prompt: str, tools: list[str] | None, timeout: int = 900) -> str:
    args = [CLAUDE_BIN, "-p", prompt, "--model", CLAUDE_MODEL,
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


def parse_json(text: str) -> dict:
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        raise RuntimeError("Claude の答えにJSONがありませんでした")
    return json.loads(text[start:end + 1])


# ---------------------------------------------------------------- 材料集め

def study_records(today: dt.date, days: int = 3) -> str:
    out = []
    for i in range(days, 0, -1):
        d = today - dt.timedelta(days=i - 1)
        path = os.path.join(VAULT, "School", "Study Record", d.strftime("%Y.%m.%d") + ".md")
        text = read_text(path, 4000)
        if text:
            out.append(f"--- {d.isoformat()} ---\n{text}")
    return "\n\n".join(out)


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


def materials() -> list[dict]:
    """問題を作れる教材(文字に起こしたもの)。成績・テストの答案は除く。"""
    out = []
    for path in sorted(glob.glob(os.path.join(VAULT, "School", "**", "*.ocr.md"),
                                 recursive=True)):
        rel = os.path.relpath(path, VAULT)
        if "成績・テスト結果" in rel:
            continue
        out.append({"id": f"m{len(out) + 1}", "path": path, "title": rel[:-len(".ocr.md")],
                    "chars": os.path.getsize(path)})
    return out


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
          "task": "具体的にやること(教材・範囲・やり方まで)",
          "minutes": 20,
          "reason": "なぜ今これをやるか(提出日・小テスト・弱点など)",
          "due": "YYYY-MM-DD または \\"\\"",
          "note_id": "関係する既存ノートの note_id(下の一覧にあるときだけ)。無ければ \\"\\"",
          "assignment_id": "既存の問題(下の一覧)を解くときはその assignment_id。無ければ \\"\\"",
          "problems": null                 // データのある教材から問題ノートを作るとき: {"material": "m3", "range": "範囲", "count": 10}
        }
      ]
    }
  ],
  "deadlines": [ {"date": "YYYY-MM-DD", "title": "提出物・小テスト・考査", "subject": "教科"} ],
  "untilTest": { "title": "次の大きなテスト", "date": "YYYY-MM-DD",
                 "days": [ {"date": "YYYY-MM-DD", "focus": "その日の重点"} ] },
  "notes": "注意すること(部活・行事・体調など)"
}"""


def build_prompt(today: dt.date, now: dt.datetime, request: str, source: str,
                 pb_ctx: dict, mats: list[dict], review: dict | None = None) -> str:
    combined = read_text(os.path.join(ROUTINE_OUT, "combined-input.txt"), 60000)
    profile = section(combined, "# 生徒プロフィール", "\n# ", 3000)
    classroom = section(combined, "## RAW: Classroom ToDo", "\n## RAW", 9000)
    sapuri = read_text(os.path.join(ROUTINE_OUT, "studysapuri.txt"), 3000)
    studyplus = read_text(os.path.join(ROUTINE_OUT, "studyplus.txt"), 1500)
    timetable = read_text(os.path.join(ROUTINE_OUT, "timetable-result.md"), 2500)
    mat_list = "\n".join(f"- {m['id']}: {m['title']} ({m['chars'] // 1000}k字)" for m in mats)
    later = source == "app" and now.hour >= 9
    return f"""あなたは高校2年生の学習マネージャーです。今日 {today.isoformat()}({WEEKDAYS[today.weekday()]})の
過ごし方を、時間帯ごとに細かく決めてください。問題を出すことが目的ではなく、成績・課題の提出日・
小テスト・考査・部活などの状況をふまえて「朝起きたら何をするか」「何限の授業中の内職で何をするか」
「帰宅後に何をするか」を、本人がそのまま動けるレベルで管理するのが役割です。

## 役割分担
- Study Record(朝ルーチン)の「明日の学習プラン」は、どの課題をやるかの大まかな告知。前日の Study Record に
  書かれた今日の分を土台にし、それを時間帯ごとの具体的な作業(教材・範囲・やり方・分数)に落とし込むのが、あなたの役割。
  告知にないものを足すのは、提出日・小テスト・前日にできなかったことなど、理由があるときだけにする。

## 手順
1. Googleカレンダー(読み取りの道具だけ使える)で、今日の予定(授業の時間割・小テスト・提出・部活・行事)と、
   今日から14日先までの小テスト・考査・提出の予定を調べる。予定の作成・変更・削除は絶対にしない。
2. 下の材料と合わせて、Study Record の告知・提出日が近いもの・小テスト・弱点・前日にできなかったことを優先して計画する。
3. 内職は、体育・実技・小テストがある授業・内職できない授業では入れない。授業ごとに「内職で何をするか」を決める。
4. 「データのある教材」(下の一覧)の範囲を練習するときは、items の problems に教材IDと範囲と問題数を入れる
   (問題ノートを自動で作り、予定から開けるようにする。1日に{MAX_PROBLEM_SETS}つまで)。範囲が複数のファイルに
   またがるときは、material を ["m3", "m4"] のような配列にする。Vintage などはページ範囲(印刷のページ番号)ごとの
   ファイルになっているので、小テスト・課題の範囲(例 p.250-265)に合うものを選ぶ。
5. 既存のノート・問題に関係する項目は note_id / assignment_id を入れる(一覧にあるものだけ。作り話をしない)。
{"6. いまは " + now.strftime("%H:%M") + " なので、これより前の時間帯は入れない。" if later else ""}
{f"7. 前に間違えた問題の復習ノートを作ってある(assignment_id={review['assignment_id']}、{review['count']}問、"
 f"教科: {'・'.join(review['subjects'])})。1問1〜2分の目安で、通学中やすき間時間などどこかに必ず1項目として入れ、"
 f"その項目の assignment_id にこのIDを入れる(problems は入れない)。" if review else ""}

## 本人からの要望
{request or "(特になし)"}

## 出力
次の形のJSONだけを出力する(前置き・コードブロック・コメントは不要)。
{SCHEMA}

## 材料: 生徒プロフィール
{profile}

## 材料: Classroom の課題(提出日つき)
{classroom}

## 材料: 時間割の取り込み結果
{timetable}

## 材料: 成績
{grades()}

## 材料: 最近の Study Record(前日からの引き継ぎ・前日の学習プランを含む)
{study_records(today)}

## 材料: スタディサプリ / Studyplus
{sapuri}
{studyplus}

## 材料: アプリ(プリントノート)のノート一覧・問題・勉強記録・昨日の予定とチェック
{json.dumps(pb_ctx, ensure_ascii=False)[:30000]}

## データのある教材(問題を作れる)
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
    prompt = f"""次は教材「{mat['title']}」を文字に起こしたもの(スキャンの自動読み取りなので誤字を含む)です。
範囲「{spec.get('range', '')}」から、{count}問の問題と解答を作ってください。
- 教材が問題集(Vintage・ターゲットの確認テストなど)なら、その範囲の問題を、教材の問題番号を残してそのまま出題する
  (小テストは本の問題から出るため)。読み取りの誤字は文脈から直す。解答と解説も教材の解説から書く。
- 教材が問題集でなければ、書かれている内容だけを使って練習問題を作る。
- 手書きで解ける形(番号つき・書き込む欄・選択肢)にする。
次のJSONだけを出力します:
{{"title": "問題ノートの名前(教科・教材・範囲が分かるもの)",
  "problems_markdown": "問題(Markdown。1問ごとに番号、解答欄として下線や空欄を入れる)",
  "answers_markdown": "解答と短い解説(Markdown、番号は問題と同じ)"}}

教材:
{text}
"""
    data = parse_json(run_claude(prompt, None, timeout=600))
    return {
        "title": str(data.get("title") or f"{item.get('subject', '')} {spec.get('range', '')}")[:120],
        "problems": str(data.get("problems_markdown") or ""),
        "answers": str(data.get("answers_markdown") or ""),
        "material": mat["title"],
        "range": str(spec.get("range") or ""),
    }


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
        pb = PocketBase()
        mats = materials()
        try:
            review = review_cycle.prepare_review_note(pb, today, record_id)
        except Exception as error:  # noqa: BLE001 - 復習が作れなくても予定は作る
            print(f"review note failed: {error}", file=sys.stderr)
            review = None
        prompt = build_prompt(today, now, args.request.strip()[:1500], args.source,
                              app_context(pb, today), mats, review)
        status(args.status, state="running", stage="Claudeが今日の予定を考えています")
        agenda = parse_json(run_claude(prompt, CALENDAR_READ_TOOLS, timeout=900))
        if not isinstance(agenda.get("blocks"), list):
            raise RuntimeError("予定の形が正しくありません")

        by_id = {m["id"]: m for m in mats}
        made = 0
        for block in agenda["blocks"]:
            for item in block.get("items") or []:
                spec = item.get("problems")
                if not isinstance(spec, dict) or made >= MAX_PROBLEM_SETS:
                    item.pop("problems", None)
                    continue
                status(args.status, state="running",
                       stage=f"問題ノートを作っています({made + 1})")
                try:
                    content = make_problem_set(item, by_id, today)
                except Exception as error:  # noqa: BLE001 - 予定そのものは出す
                    item["problemError"] = str(error)[:200]
                    continue
                made += 1
                aid = f"{today.isoformat()}_agenda_{made}"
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

        agenda.update({"date": today.isoformat(), "source": args.source,
                       "generatedAt": now.isoformat(timespec="seconds"),
                       "request": args.request.strip()[:300]})
        pb.put_kv(f"agenda:{today.isoformat()}", agenda)
        status(args.status, state="done", stage="できあがりました", date=today.isoformat())
        return 0
    except Exception as error:  # noqa: BLE001
        status(args.status, state="error", stage="失敗しました", error=str(error)[:500])
        print(f"agenda failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
