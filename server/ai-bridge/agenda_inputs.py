"""予定づくり(agenda_job)に渡す材料を、意味を変えずに短くする。

1. AIを使わない整理(品質が変わらない): アプリの勉強記録を集計し直す、昨日の予定とチェックを
   1行ずつにまとめる、Classroom・スタサプのページの写しからメニューなどの行を除く。
2. 文章の要約(ローカルAI): おととい以前の Study Record。要約が元の文章の日付を全部
   残しているかを確かめ、だめなら元の文章を使う。結果は ~/printnote-ai/digests/ にとっておく。
"""

from __future__ import annotations

import collections
import hashlib
import json
import os
import re
import urllib.request

HOME = os.path.expanduser("~")
DIGESTS = os.path.join(HOME, "printnote-ai", "digests")
LOCAL_URL = os.environ.get("DECK_LOCAL_URL", "http://127.0.0.1:8093")
LOCAL_MODEL = os.environ.get("DECK_LOCAL_MODEL", "qwen3:30b-a3b")


# ---- 1. AIを使わない整理 ----

def _minutes(seconds: float) -> int:
    return int(round(seconds / 60))


def compact_app_context(ctx: dict) -> str:
    """app_context の結果を、予定づくりに要る情報だけの短い文章にする。"""
    out = []
    notes = ctx.get("notes") or []
    if notes:
        out.append("### ノート一覧 (note_id: フォルダ / 題名 / 教科)")
        out += [f"- {n.get('note_id')}: {n.get('folder') or '-'} / {n.get('title') or '(無題)'}"
                + (f" / {n['subject']}" if n.get("subject") else "") for n in notes]
    assignments = ctx.get("assignments") or []
    if assignments:
        out.append("### 問題ノート (assignment_id: 種類 / 題名 / 取り組む日→本番 / 状態 / 点数・弱点)")
        for a in assignments:
            extra = " ".join(x for x in (a.get("score") or "", "・".join(a.get("weak_tags") or [])) if x)
            out.append(f"- {a.get('assignment_id')}: {a.get('kind')} / {a.get('title')} / "
                       f"{a.get('for_date') or '-'}→{a.get('due') or '-'} / {a.get('status')}"
                       + (f" / {extra}" if extra else ""))
    logs = ctx.get("studyLogs") or []
    if logs:
        out.append("### アプリでの勉強記録 (日ごと・分)")
        days: dict[str, dict] = collections.defaultdict(
            lambda: {"subjects": collections.Counter(), "notes": collections.Counter(),
                     "cards": collections.Counter(), "again": collections.Counter()})
        for row in logs:
            m = re.match(r"studyLog:(\d{4}-\d{2}-\d{2})", str(row.get("key")))
            data = row.get("data") or {}
            if not m or not isinstance(data, dict):
                continue
            day = days[m.group(1)]
            for _, note in (data.get("notes") or {}).items():
                if not isinstance(note, dict):
                    continue
                sec = float(note.get("seconds") or 0)
                subject = note.get("subject") or note.get("folder") or "その他"
                day["subjects"][subject] += sec
                day["notes"][note.get("title") or "(無題)"] += sec
            for deck, c in (data.get("cards") or {}).items():
                if not isinstance(c, dict):
                    continue
                day["subjects"][c.get("subject") or "カード"] += float(c.get("seconds") or 0)
                day["cards"][deck] += int(c.get("recalled") or 0) + int(c.get("again") or 0)
                day["again"][deck] += int(c.get("again") or 0)
        for d in sorted(days):
            v = days[d]
            subj = "、".join(f"{s} {_minutes(t)}" for s, t in v["subjects"].most_common() if t >= 60)
            notes_s = "、".join(f"{n} {_minutes(t)}" for n, t in v["notes"].most_common(8) if t >= 180)
            cards = "、".join(f"{k} {n}枚(もう一度{v['again'][k]})" for k, n in v["cards"].most_common())
            out.append(f"- {d}: 教科別 {subj or 'なし'}"
                       + (f" ／ ノート {notes_s}" if notes_s else "")
                       + (f" ／ カード {cards}" if cards else ""))
    agenda = ctx.get("yesterdayAgenda") or {}
    if isinstance(agenda, dict) and agenda.get("blocks"):
        checked = set(((ctx.get("yesterdayChecks") or {}).get("checked") or {}).keys())
        out.append("### 昨日の予定とチェック (✓=やった / 未=やっていない)")
        for b in agenda["blocks"]:
            for it in b.get("items") or []:
                mark = "✓" if it.get("id") in checked else "未"
                out.append(f"- {mark} {b.get('start', '')} {b.get('slot', '')}: {it.get('task', '')}"
                           + (f" [{it.get('subject')}]" if it.get("subject") else ""))
    today_checks = ((ctx.get("todayChecks") or {}).get("checked") or {})
    if today_checks:
        out.append(f"### 今日の予定でもうチェックした項目: {', '.join(sorted(today_checks))}")
    known = {"notes", "assignments", "studyLogs", "yesterdayAgenda", "yesterdayChecks", "todayChecks"}
    rest = {k: v for k, v in ctx.items() if k not in known}
    if rest:
        out.append("### そのほか\n" + json.dumps(rest, ensure_ascii=False)[:4000])
    return "\n".join(out)


# Classroom・スタサプのページの写しに混ざる、メニューなどの行。
_NAV = {
    "メイン コンテンツにスキップ", "メインメニュー", "Classroom", "ToDo", "ホーム", "カレンダー",
    "Gemini", "登録科目", "アーカイブされたクラス", "設定", "講座一覧", "学習プラン", "マイ講座",
    "テキスト購入", "先週の人気講義ランキング", "9+",
}


def clean_page_text(text: str) -> str:
    """Webページの写しから、メニュー・1文字だけの行・続けて同じ行を除く。"""
    out: list[str] = []
    for line in (text or "").splitlines():
        s = line.strip()
        if not s or s in _NAV or len(s) == 1:
            continue
        if out and out[-1] == s:
            continue
        out.append(s)
    return "\n".join(out)


# ---- 2. ローカルAIの要約(確かめてから使う) ----

DATE = re.compile(r"(\d{1,2})[/月](\d{1,2})日?|\d{4}-(\d{2})-(\d{2})")


def _dates(text: str) -> set[str]:
    found = set()
    for m in DATE.finditer(text):
        if m.group(1):
            found.add(f"{int(m.group(1))}/{int(m.group(2))}")
        else:
            found.add(f"{int(m.group(3))}/{int(m.group(4))}")
    return found


def verify(source: str, digest: str) -> bool:
    """要約が使えるか: 元の文章の日付を全部含み、十分に短いこと。"""
    if not digest.strip() or len(digest) > len(source) * 0.6:
        return False
    return _dates(source) <= _dates(digest)


def _local(prompt: str, timeout: int = 300) -> str:
    """ローカルAIに箇条書きを書かせる。JSONで答えさせ、考える過程が混ざらないようにする。"""
    payload = {"model": LOCAL_MODEL, "stream": False, "think": False, "format": "json",
               "messages": [{"role": "user", "content": prompt + '\n\n次のJSONだけを出力する: {"summary": ["箇条書き1行", ...]}'}],
               "options": {"num_ctx": 16384, "temperature": 0.1, "num_predict": 2048}}
    req = urllib.request.Request(f"{LOCAL_URL}/api/chat", data=json.dumps(payload).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        text = (json.load(r).get("message") or {}).get("content", "")
    items = json.loads(text).get("summary") or []
    return "\n".join(f"- {str(x).lstrip('-・ ').strip()}" for x in items if str(x).strip())


def local_available() -> bool:
    try:
        with urllib.request.urlopen(f"{LOCAL_URL}/api/tags", timeout=5) as r:
            return LOCAL_MODEL in [m.get("name") for m in json.load(r).get("models", [])]
    except Exception:  # noqa: BLE001 - 届かなければ使わない
        return False


STUDY_RECORD_PROMPT = """次は高校生の1日の学習記録(Study Record)です。翌々日以降の学習計画を立てる人が
読む要約を、元の文章の半分以下の長さで書いてください。
必ず残すこと: 日付(元の書き方のまま全部)、科目と範囲、やったこと・やっていないこと、
要復習・あいまいな所、未提出・締切、本人の悩みや決めたこと、AIレビューの指摘のうち今後に関わるもの。
数字(点数・ページ・問題番号・時間)は変えない。推測で足さない。箇条書きで、前置きは書かない。

{text}"""


def digest(name: str, source: str, prompt: str) -> str | None:
    """要約(とっておいたもの、無ければローカルAIで作る)。使えなければ None。"""
    if not source.strip():
        return None
    key = hashlib.sha256((prompt + source).encode()).hexdigest()[:16]
    path = os.path.join(DIGESTS, f"{name}.json")
    try:
        with open(path, encoding="utf-8") as f:
            saved = json.load(f)
        if saved.get("key") == key:
            return saved.get("digest") if saved.get("ok") else None
    except (OSError, json.JSONDecodeError):
        pass
    if not local_available():
        return None
    try:
        text = _local(prompt.format(text=source))
        missing = _dates(source) - _dates(text)
        if missing:
            # 要約で落ちた日付がある行は、元の文章のまま後ろに添える(締切などを落とさない)。
            kept = [ln.strip() for ln in source.splitlines()
                    if ln.strip() and _dates(ln) & missing]
            text += "\n(元の文章から)\n" + "\n".join(kept)
    except Exception:  # noqa: BLE001 - 作れなければ元の文章を使う
        return None
    ok = verify(source, text)
    os.makedirs(DIGESTS, exist_ok=True)
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump({"key": key, "ok": ok, "digest": text, "chars": [len(source), len(text)]},
                  f, ensure_ascii=False)
    os.replace(path + ".tmp", path)
    return text if ok else None
