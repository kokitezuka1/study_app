#!/usr/bin/env python3
"""ノートアプリのコネクタ: 秘書の MCP に足す「読む道具」と「予定・問題を足す道具」。

app_do(アプリへの命令)は、端末がアプリを開くまで動かない。ここの道具は家のサーバーの
PocketBase を直接読む/書くので、アプリを開いていなくても動く。

- 読む: ノートの一覧と中身(テキストボックス・抽出文字・手書きの読み取り)、カードの束とカード、
  1日の予定とチェック、問題(assignments)
- 書く: 予定に項目を足す/外す、問題ノートを足す/外す
  - 書けるのは「Duet が足したもの」だけ。ほかの項目・ノート・カードは触らない
    (ノートやカードの中身を変えるのは、控えと「元に戻す」がある app_do の役目)。
  - 予定は毎朝の予定づくり(agenda_job.py)が丸ごと作り直すので、足した項目は
    kv `duet:agendaAdds:{日付}` にも置き、作り直しのあとに merge_duet_items() で入れ直す。
  - 1日の書き込みは WRITE_LIMIT 件まで。書いたことは LOG に1行ずつ残す。

秘書の MCP(~/secretary の voice_tools.py など)からは、TOOLS を道具として登録し、
call(name, args) を呼ぶ。使い方は notes-connector.md。
"""

from __future__ import annotations

import datetime as dt
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

JST = dt.timezone(dt.timedelta(hours=9))
LOG = os.path.expanduser(os.environ.get("NOTES_CONNECTOR_LOG", "~/printnote-ai/notes-connector.log"))
WRITE_LIMIT = int(os.environ.get("NOTES_CONNECTOR_WRITE_LIMIT", "40"))
ADDS_PREFIX = "duet:agendaAdds:"
COUNT_PREFIX = "duet:writes:"
DUET_BLOCK_ID = "duet"
DUET_BLOCK_SLOT = "Duetが足した予定"
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")

_pb = None


def pocketbase():
    """agenda_job の PocketBase をそのまま使う(合言葉の読み方・record id が同じになる)。"""
    global _pb
    if _pb is None:
        import agenda_job  # noqa: PLC0415 - サーバーでだけ読み込む
        _pb = agenda_job.PocketBase()
    return _pb


def record_id(name: str) -> str:
    import hashlib
    return hashlib.sha1(name.encode()).hexdigest()[:15]


def today() -> dt.date:
    return dt.datetime.now(JST).date()


def _date(value, default: dt.date | None = None) -> str:
    text = str(value or "").strip()
    if not text:
        return (default or today()).isoformat()
    if text in ("今日", "today"):
        return today().isoformat()
    if text in ("明日", "tomorrow"):
        return (today() + dt.timedelta(days=1)).isoformat()
    if not DATE_RE.match(text):
        raise ValueError("日付は YYYY-MM-DD で書いてください")
    dt.date.fromisoformat(text)
    return text


def _int(value, default: int, lo: int, hi: int) -> int:
    try:
        n = int(value)
    except (TypeError, ValueError):
        n = default
    return max(lo, min(n, hi))


def _q(text: str) -> str:
    """PocketBase の filter に入れる文字列(" と \\ を外す)。"""
    return str(text).replace("\\", "").replace('"', "")[:100]


def _log(action: str, detail: dict) -> None:
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps({"at": dt.datetime.now(JST).isoformat(timespec="seconds"),
                                "action": action, **detail}, ensure_ascii=False) + "\n")
    except OSError:
        pass


def _count_write(pb) -> None:
    key = COUNT_PREFIX + today().isoformat()
    data = pb.kv(key) or {}
    n = int(data.get("n", 0))
    if n >= WRITE_LIMIT:
        raise RuntimeError(f"今日の書き込みは上限({WRITE_LIMIT}件)に達しました")
    pb.put_kv(key, {"n": n + 1})


# ---------------------------------------------------------------- 読む

def _notes(pb) -> list[dict]:
    out = []
    for row in pb.list("notes", "deleted != true", per_page=500):
        meta = row.get("meta") or {}
        if not isinstance(meta, dict):
            continue
        out.append({
            "note_id": row.get("note_id"),
            "title": meta.get("title", ""),
            "subject": meta.get("subject", ""),
            "folder": meta.get("group", ""),
            "pages": len(meta.get("pageIds") or []),
            "trashed": bool(meta.get("trashed")),
            "created": meta.get("created", ""),
            "updated": row.get("updated", ""),
            "_meta": meta,
        })
    return out


def _find_note(pb, note: str) -> dict:
    note = str(note or "").strip()
    if not note:
        raise ValueError("note(ノートの id か題)が要ります")
    notes = _notes(pb)
    for n in notes:
        if n["note_id"] == note:
            return n
    exact = [n for n in notes if n["title"] == note and not n["trashed"]]
    if len(exact) == 1:
        return exact[0]
    part = [n for n in notes if note in n["title"] and not n["trashed"]]
    if len(part) == 1:
        return part[0]
    if not exact and not part:
        raise ValueError(f"「{note}」というノートが見つかりません")
    names = "、".join(f"{n['title']}({n['note_id']})" for n in (exact or part)[:8])
    raise ValueError(f"「{note}」に当たるノートが複数あります: {names}")


def notes_search(args: dict) -> dict:
    pb = pocketbase()
    query = str(args.get("query") or "").strip()
    subject = str(args.get("subject") or "").strip()
    folder = str(args.get("folder") or "").strip()
    trashed = bool(args.get("trashed"))
    limit = _int(args.get("limit"), 30, 1, 200)
    rows = []
    for n in _notes(pb):
        if n["trashed"] != trashed:
            continue
        if query and query not in n["title"]:
            continue
        if subject and subject != n["subject"]:
            continue
        if folder and not str(n["folder"]).startswith(folder):
            continue
        rows.append({k: v for k, v in n.items() if not k.startswith("_")})
    rows.sort(key=lambda n: str(n["updated"]), reverse=True)
    return {"count": len(rows), "notes": rows[:limit]}


def _page_text(page: dict) -> str:
    parts = []
    for t in page.get("textNotes") or []:
        if isinstance(t, dict) and str(t.get("text") or "").strip():
            parts.append("[テキスト] " + str(t["text"]).strip())
    if str(page.get("handwrittenText") or "").strip():
        parts.append("[手書きの読み取り] " + str(page["handwrittenText"]).strip())
    if str(page.get("txt") or "").strip():
        parts.append("[ページの文字] " + str(page["txt"]).strip())
    labels = [str(s.get("label")) for s in page.get("stickers") or []
              if isinstance(s, dict) and s.get("label")]
    if labels:
        parts.append("[暗記付箋] " + " / ".join(labels))
    return "\n".join(parts)


def note_text(args: dict) -> dict:
    pb = pocketbase()
    note = _find_note(pb, args.get("note"))
    max_chars = _int(args.get("max_chars"), 20000, 500, 120000)
    start = _int(args.get("from_page"), 1, 1, 100000)
    order = [str(p) for p in note["_meta"].get("pageIds") or []]
    rows = pb.list("pages", f'note_id = "{_q(note["note_id"])}" && deleted != true', per_page=500)
    by_id = {r.get("page_id"): r.get("data") or {} for r in rows}
    pages, used, cut = [], 0, False
    for i, pid in enumerate(order, start=1):
        if i < start:
            continue
        text = _page_text(by_id.get(pid) or {})
        if used + len(text) > max_chars:
            text = text[:max(0, max_chars - used)]
            cut = True
        used += len(text)
        pages.append({"page": i, "page_id": pid, "text": text})
        if cut:
            break
    meta = note["_meta"]
    return {
        "note_id": note["note_id"], "title": note["title"], "subject": note["subject"],
        "folder": note["folder"], "pages": len(order),
        "outline": meta.get("outline") or [],
        "vocabulary": [{"word": v.get("word"), "meaning": v.get("meaning")}
                       for v in (meta.get("vocabulary") or []) if isinstance(v, dict)][:200],
        "text": pages,
        "truncated": cut,
        "note": "文字は、テキストボックス・ページの文字(PDFなど)・手書きの読み取りだけ。"
                "手書きの線そのものは読めない。続きは from_page で。",
    }


def decks_overview(args: dict) -> dict:
    import agenda_job  # noqa: PLC0415
    pb = pocketbase()
    text, index = agenda_job.deck_list(pb, today())
    return {"decks": text, "ids": sorted(index.keys())}


def deck_cards(args: dict) -> dict:
    import agenda_job  # noqa: PLC0415
    pb = pocketbase()
    deck = str(args.get("deck") or "").strip()
    index = pb.kv("decks") or {}
    if deck not in index:
        hits = [k for k, v in index.items() if isinstance(v, dict) and deck and deck in str(v.get("title", ""))]
        if len(hits) != 1:
            raise ValueError(f"束「{deck}」が見つかりません。decks_overview の ids から選んでください")
        deck = hits[0]
    entry = index[deck]
    part_filter = args.get("part")
    limit = _int(args.get("limit"), 50, 1, 300)
    offset = _int(args.get("offset"), 0, 0, 100000)
    only = str(args.get("only") or "")
    progress = agenda_job.card_progress(pb).get(deck, {})
    day = today().isoformat()
    cards = []
    for part in sorted((entry.get("parts") or {}).keys(), key=lambda p: (len(str(p)), str(p))):
        if part_filter not in (None, "") and str(part) != str(part_filter):
            continue
        for c in (pb.kv(f"deck:{deck}:{part}") or {}).get("cards") or []:
            if not isinstance(c, dict):
                continue
            st = progress.get(c.get("id"), {})
            due = (st.get("d") or "9999") <= day
            weak = int(st.get("w", 0)) >= 2 and float(st.get("st", 0)) < 21
            if only == "due" and not due:
                continue
            if only == "weak" and not weak:
                continue
            if only == "new" and st:
                continue
            cards.append({
                "id": c.get("id"), "part": part, "no": c.get("no"), "page": c.get("page"),
                "front": c.get("front", ""), "answer": c.get("answer", ""),
                "choices": c.get("choices") or [], "point": c.get("point", ""),
                "learned": float(st.get("st", 0)) >= 7, "due": due, "weak": weak,
                "seen": bool(st),
            })
    return {"deck": deck, "title": entry.get("title", ""), "subject": entry.get("subject", ""),
            "count": len(cards), "cards": cards[offset:offset + limit]}


def agenda_day(args: dict) -> dict:
    pb = pocketbase()
    date = _date(args.get("date"))
    agenda = pb.kv(f"agenda:{date}")
    checks = pb.kv(f"agendaChecks:{date}") or {}
    if not agenda:
        return {"date": date, "agenda": None, "checks": checks,
                "note": "この日の予定はまだありません"}
    return {"date": date, "agenda": agenda, "checks": checks}


def problems_list(args: dict) -> dict:
    pb = pocketbase()
    status = str(args.get("status") or "").strip()
    limit = _int(args.get("limit"), 30, 1, 200)
    filt = "deleted != true"
    if status:
        filt += f' && status = "{_q(status)}"'
    rows = []
    for row in pb.list("assignments", filt, sort="-for_date", per_page=limit):
        result = row.get("result") or {}
        rows.append({
            "assignment_id": row.get("assignment_id"), "title": row.get("title"),
            "subject": row.get("subject"), "kind": row.get("kind"),
            "for_date": row.get("for_date"), "due": row.get("due"),
            "status": row.get("status"), "note_id": row.get("note_id") or "",
            "score": f"{result.get('score')}/{result.get('total')}" if result else "",
            "by_duet": (row.get("source") or {}).get("by") == "duet",
        })
    return {"count": len(rows), "problems": rows}


def problem_read(args: dict) -> dict:
    pb = pocketbase()
    aid = str(args.get("id") or "").strip()
    row = pb.get("assignments", record_id("a:" + aid))
    if not row or row.get("deleted"):
        raise ValueError(f"問題「{aid}」が見つかりません")
    keep = ("assignment_id", "title", "subject", "kind", "for_date", "due", "status",
            "source", "content", "result", "note_id", "submitted_at")
    return {k: row.get(k) for k in keep}


# ---------------------------------------------------------------- 書く(Duet が足したものだけ)

def _adds(pb, date: str) -> list[dict]:
    items = (pb.kv(ADDS_PREFIX + date) or {}).get("items") or []
    return [i for i in items if isinstance(i, dict)]


def merge_duet_items(pb, date: str, agenda: dict) -> dict:
    """Duet が足した項目を、予定の「Duetが足した予定」の時間帯に入れ直す。
    agenda_job.py が予定を書く直前に呼ぶ(作り直しで消えないように)。何度呼んでも同じになる。"""
    adds = _adds(pb, date)
    blocks = [b for b in agenda.get("blocks") or []
              if not (isinstance(b, dict) and b.get("id") == DUET_BLOCK_ID)]
    if adds:
        blocks.append({"id": DUET_BLOCK_ID, "slot": DUET_BLOCK_SLOT, "start": "", "end": "",
                       "kind": "home", "items": adds})
    agenda["blocks"] = blocks
    return agenda


def _save_agenda(pb, date: str, adds: list[dict]) -> None:
    pb.put_kv(ADDS_PREFIX + date, {"items": adds})
    agenda = pb.kv(f"agenda:{date}") or {
        "date": date, "summary": "", "blocks": [], "source": "duet",
        "generatedAt": dt.datetime.now(JST).isoformat(timespec="seconds")}
    pb.put_kv(f"agenda:{date}", merge_duet_items(pb, date, agenda))


def agenda_item_add(args: dict) -> dict:
    pb = pocketbase()
    date = _date(args.get("date"))
    task = str(args.get("task") or "").strip()
    if not task:
        raise ValueError("task(やること)が要ります")
    adds = _adds(pb, date)
    n = max([int(str(i.get("id", "duet-0")).rsplit("-", 1)[-1] or 0) for i in adds] + [0]) + 1
    item = {"id": f"duet-{n}", "subject": str(args.get("subject") or "")[:20],
            "task": task[:120], "minutes": _int(args.get("minutes"), 20, 1, 600), "by": "duet"}
    for key, limit in (("reason", 60), ("start", 5), ("note_id", 200), ("assignment_id", 200)):
        if str(args.get(key) or "").strip():
            item[key] = str(args[key]).strip()[:limit]
    if args.get("due"):
        item["due"] = _date(args.get("due"))
    cards = args.get("cards")
    if isinstance(cards, dict) and cards.get("deck"):
        import agenda_job  # noqa: PLC0415
        if cards["deck"] not in (pb.kv("decks") or {}):
            raise ValueError(f"束「{cards['deck']}」がありません")
        item["cards"] = agenda_job.clean_cards_spec(cards)
    if any(i.get("task") == item["task"] and i.get("subject") == item["subject"] for i in adds):
        return {"ok": True, "date": date, "note": "同じ項目がもう足してあります", "items": adds}
    _count_write(pb)
    adds.append(item)
    _save_agenda(pb, date, adds)
    _log("agenda_item_add", {"date": date, "item": item})
    return {"ok": True, "date": date, "item": item,
            "note": "アプリの予定の「Duetが足した予定」に出ます。同期のあとに見えます"}


def agenda_item_remove(args: dict) -> dict:
    pb = pocketbase()
    date = _date(args.get("date"))
    iid = str(args.get("item") or "").strip()
    if not iid.startswith("duet-"):
        raise ValueError("外せるのは Duet が足した項目(id が duet- で始まるもの)だけです")
    adds = _adds(pb, date)
    left = [i for i in adds if i.get("id") != iid]
    if len(left) == len(adds):
        return {"ok": True, "date": date, "note": "その項目はもうありません"}
    _count_write(pb)
    _save_agenda(pb, date, left)
    _log("agenda_item_remove", {"date": date, "item": iid})
    return {"ok": True, "date": date, "removed": iid}


def problem_add(args: dict) -> dict:
    pb = pocketbase()
    title = str(args.get("title") or "").strip()
    problems = str(args.get("problems_markdown") or "").strip()
    answers = str(args.get("answers_markdown") or "").strip()
    if not title or not problems:
        raise ValueError("title と problems_markdown が要ります")
    for_date = _date(args.get("for_date"))
    base = f"{for_date}_duet_"
    taken = {r.get("assignment_id") for r in
             pb.list("assignments", f'assignment_id ~ "{_q(base)}"', per_page=200)}
    for row in pb.list("assignments", f'assignment_id ~ "{_q(base)}" && deleted != true', per_page=200):
        if row.get("title") == title[:400]:
            return {"ok": True, "assignment_id": row.get("assignment_id"),
                    "note": "同じ題の問題がもうあります"}
    n = 1
    while f"{base}{n}" in taken:
        n += 1
    aid = f"{base}{n}"
    _count_write(pb)
    pb.upsert("assignments", record_id("a:" + aid), {
        "assignment_id": aid, "kind": "daily",
        "subject": str(args.get("subject") or "")[:40], "title": title[:400],
        "for_date": for_date, "due": _date(args.get("due"), dt.date.fromisoformat(for_date))
        if args.get("due") else "",
        "source": {"by": "duet", "material": str(args.get("material") or "")[:200],
                   "ranges": [str(args.get("range") or "")[:200]]},
        "status": "new",
        "content": {"problems_markdown": problems[:60000], "answers_markdown": answers[:60000]},
        "deleted": False, "device": "server", "edited": int(time.time() * 1000),
    })
    _log("problem_add", {"assignment_id": aid, "title": title[:80]})
    out = {"ok": True, "assignment_id": aid,
           "note": "アプリの問題に出ます(開くと問題ノートになります)。採点はいつもの採点の流れ"}
    if args.get("add_to_agenda"):
        out["agenda"] = agenda_item_add({
            "date": for_date, "subject": args.get("subject"), "task": f"問題: {title}"[:120],
            "minutes": args.get("minutes") or 20, "assignment_id": aid})
    return out


def problem_remove(args: dict) -> dict:
    pb = pocketbase()
    aid = str(args.get("id") or "").strip()
    row = pb.get("assignments", record_id("a:" + aid))
    if not row or (row.get("source") or {}).get("by") != "duet":
        raise ValueError("外せるのは Duet が足した問題だけです")
    if row.get("deleted"):
        return {"ok": True, "note": "もう外してあります"}
    if row.get("status") not in ("new", "", None):
        raise ValueError("もう解き始めた問題は外しません(アプリで消してください)")
    _count_write(pb)
    pb.upsert("assignments", record_id("a:" + aid),
              {"deleted": True, "device": "server", "edited": int(time.time() * 1000)})
    _log("problem_remove", {"assignment_id": aid})
    return {"ok": True, "removed": aid}


# ---------------------------------------------------------------- 道具の一覧

def _schema(props: dict, required: list[str] | None = None) -> dict:
    return {"type": "object", "properties": props, "required": required or []}


S = {"type": "string"}
I = {"type": "integer"}

TOOLS = [
    {"name": "notes_search", "read_only": True, "handler": notes_search,
     "description": "【ノート・サーバー】ノートの一覧(題・教科・フォルダ・ページ数・更新日)。アプリを開かなくても読める(同期済みの分)。題の語・教科・フォルダで絞れる",
     "input_schema": _schema({"query": S, "subject": S, "folder": S,
                              "trashed": {"type": "boolean"}, "limit": I})},
    {"name": "note_text", "read_only": True, "handler": note_text,
     "description": "【ノート・サーバー】ノート1冊の文字(テキストボックス・PDFなどの文字・手書きの読み取り・暗記付箋)とアウトライン・単語帳。note は id か題",
     "input_schema": _schema({"note": S, "from_page": I, "max_chars": I}, ["note"])},
    {"name": "decks_overview", "read_only": True, "handler": decks_overview,
     "description": "【カード・サーバー】単語カードの束の一覧(枚数・覚えた数・今日の復習・苦手・次のテストの範囲)",
     "input_schema": _schema({})},
    {"name": "deck_cards", "read_only": True, "handler": deck_cards,
     "description": "【カード・サーバー】束のカード(問い・答え・メモ・覚え具合)。only=due/weak/new で絞れる",
     "input_schema": _schema({"deck": S, "part": S, "only": S, "limit": I, "offset": I}, ["deck"])},
    {"name": "agenda_day", "read_only": True, "handler": agenda_day,
     "description": "【予定・サーバー】1日の学習の予定(時間帯・項目)と、できたかのチェック。date は YYYY-MM-DD / 今日 / 明日",
     "input_schema": _schema({"date": S})},
    {"name": "problems_list", "read_only": True, "handler": problems_list,
     "description": "【問題・サーバー】問題(問題ノート)の一覧。status=new/in_progress/submitted/graded で絞れる",
     "input_schema": _schema({"status": S, "limit": I})},
    {"name": "problem_read", "read_only": True, "handler": problem_read,
     "description": "【問題・サーバー】問題1つの中身(問題と解答のMarkdown)と採点の結果",
     "input_schema": _schema({"id": S}, ["id"])},
    {"name": "agenda_item_add", "read_only": False, "handler": agenda_item_add,
     "description": "【予定・サーバー】予定に項目を1つ足す(「Duetが足した予定」の時間帯に入る。毎朝の作り直しでも残る)。cards={deck,by,from,to} でカードの範囲、assignment_id で問題をつなげる",
     "input_schema": _schema({"date": S, "task": S, "subject": S, "minutes": I, "start": S,
                              "reason": S, "due": S, "note_id": S, "assignment_id": S,
                              "cards": {"type": "object"}}, ["task"])},
    {"name": "agenda_item_remove", "read_only": False, "handler": agenda_item_remove,
     "description": "【予定・サーバー】Duet が足した予定の項目(id が duet-)を外す",
     "input_schema": _schema({"date": S, "item": S}, ["item"])},
    {"name": "problem_add", "read_only": False, "handler": problem_add,
     "description": "【問題・サーバー】問題ノートを1つ足す(問題と解答はMarkdown)。アプリで開くと手書きで解けて、いつもの採点に回る。add_to_agenda=true でその日の予定にも足す",
     "input_schema": _schema({"title": S, "subject": S, "problems_markdown": S,
                              "answers_markdown": S, "for_date": S, "due": S, "material": S,
                              "range": S, "add_to_agenda": {"type": "boolean"}, "minutes": I},
                             ["title", "problems_markdown"])},
    {"name": "problem_remove", "read_only": False, "handler": problem_remove,
     "description": "【問題・サーバー】Duet が足して、まだ手をつけていない問題を外す",
     "input_schema": _schema({"id": S}, ["id"])},
]

BY_NAME = {t["name"]: t for t in TOOLS}


def call(name: str, args: dict | None = None) -> dict:
    """道具を呼ぶ。失敗は {"ok": false, "error": "日本語1行"} で返す(例外を外に出さない)。"""
    tool = BY_NAME.get(name)
    if not tool:
        return {"ok": False, "error": f"道具「{name}」はありません"}
    try:
        return tool["handler"](args or {})
    except (ValueError, RuntimeError) as error:
        return {"ok": False, "error": str(error)[:300]}
    except Exception as error:  # noqa: BLE001
        return {"ok": False, "error": f"{type(error).__name__}: {str(error)[:200]}"}


if __name__ == "__main__":
    # 試し: python3 notes_connector.py notes_search '{"query":"英語"}'
    name = sys.argv[1] if len(sys.argv) > 1 else "notes_search"
    payload = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
    print(json.dumps(call(name, payload), ensure_ascii=False, indent=1))
