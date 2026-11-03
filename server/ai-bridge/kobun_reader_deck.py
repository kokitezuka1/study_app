#!/usr/bin/env python3
"""学びのたね（古文リーダー）の章段を、フラッシュカードの束 `kobun-reader` にする(AIを使わない)。

入力: Mac の kobun_reader_export.mjs が書き出した JSON(既定 ~/printnote-ai/kobun-reader/reader.json)。
出力: kv `deck:kobun-reader:{章段の番号}` と、目次の kv `decks` の `kobun-reader`。

章段ごとに1部分。カードは3種類(section):
- 予習：重要語・文法 … 語釈のメモがある語・敬語・助動詞・形容詞。表=本文の一節(語に【】)、裏=品詞・活用・意味
- 内容把握 … あらすじと、段ごとの本文→現代語訳
- 振り返り：テスト対策 … リーダーの「頻出」(問いと答え・解説)

今学校でやっている章段(CURRENT)を先頭に並べる。

  python3 kobun_reader_deck.py [reader.json] [--current 章段id,...]
"""

from __future__ import annotations

import datetime as dt
import html
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PocketBase  # noqa: E402

DECK = "kobun-reader"
DEFAULT_JSON = os.path.expanduser("~/printnote-ai/kobun-reader/reader.json")
CURRENT = ["sarashina-kadode"]
SECTIONS = ["予習：重要語・文法", "内容把握", "振り返り：テスト対策"]


def plain(text: str) -> str:
    """語釈メモの HTML(<b> など)を外す。"""
    return html.unescape(re.sub(r"<[^>]+>", "", text or "")).strip()


def joined(tokens: list[dict]) -> str:
    return "".join("\n" if t["c"] == "br" else t["s"] for t in tokens).strip()


def context(tokens: list[dict], i: int) -> str:
    """i 番目の語を含む一節(読点・句点で区切る)。語は【】で囲む。"""
    stops = {"、", "。", "」", "「", "　"}
    lo = i
    while lo > 0 and tokens[lo - 1]["s"] not in stops and tokens[lo - 1]["c"] != "br" and i - lo < 12:
        lo -= 1
    hi = i
    while hi + 1 < len(tokens) and tokens[hi + 1]["s"] not in stops \
            and tokens[hi + 1]["c"] != "br" and hi - i < 12:
        hi += 1
    return "".join(("【" + t["s"] + "】") if k == i else t["s"]
                   for k, t in enumerate(tokens[lo:hi + 1], lo))


def wants_word(t: dict) -> bool:
    return t["c"] in ("v", "adj", "aux", "pt", "n", "o") and bool(
        t.get("note") or t.get("kei") or t["c"] in ("aux", "adj"))


def cards_for(work: dict) -> list[dict]:
    wid = work["id"]
    name = f"{work['work']}「{work['title']}」"
    cards: list[dict] = []
    # 予習：重要語・文法
    seen = set()
    for d in work["dan"]:
        toks = d["t"]
        for i, t in enumerate(toks):
            if t["c"] in ("pn", "br") or not wants_word(t):
                continue
            key = (t["s"], t["g"], t["m"])
            if key in seen:
                continue
            seen.add(key)
            answer = f"{t['p']}（{t['g']}）\n{t['m']}" if t["g"] else f"{t['p']}\n{t['m']}"
            point = []
            if t.get("yomi"):
                point.append(f"読み：{t['yomi']}")
            if t.get("kei"):
                point.append(f"敬語：{t['kei']}")
            if t.get("note"):
                point.append(plain(t["note"]))
            cards.append({
                "id": f"{DECK}:{wid}:w{len(cards) + 1}", "no": "", "page": 0,
                "section": SECTIONS[0], "kind": "kobun",
                "front": f"{context(toks, i)}\n\n【{t['s']}】の品詞・意味は？（{name} {d['n']}）",
                "choices": [], "answer": answer, "point": "\n".join(point), "ja": d["y"],
            })
    # 内容把握
    if work.get("lede"):
        cards.append({
            "id": f"{DECK}:{wid}:summary", "no": "", "page": 0, "section": SECTIONS[1],
            "kind": "qa", "front": f"{name}（{work['author']}）のあらすじは？",
            "choices": [], "answer": work["lede"],
            "point": "範囲：" + work["range"] + (f"\n読みどころ：{work['hint']}" if work.get("hint") else ""),
            "ja": "",
        })
    for d in work["dan"]:
        if not d["y"]:
            continue
        cards.append({
            "id": f"{DECK}:{wid}:dan{d['n']}", "no": "", "page": 0, "section": SECTIONS[1],
            "kind": "qa", "front": f"〔{name} {d['n']}〕次の本文の内容は？\n\n{joined(d['t'])}",
            "choices": [], "answer": d["y"], "point": "", "ja": "",
        })
    # 振り返り：テスト対策
    for n, s in enumerate(work.get("spots") or [], 1):
        cards.append({
            "id": f"{DECK}:{wid}:spot{n}", "no": "", "page": 0, "section": SECTIONS[2],
            "kind": "qa", "front": f"［{s.get('t', '')}］{s.get('q', '')}（{name} {s.get('d', '')}）",
            "choices": [], "answer": s.get("a", ""), "point": plain(s.get("w", "")), "ja": "",
        })
    return cards


def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    current = CURRENT
    if "--current" in sys.argv:
        current = sys.argv[sys.argv.index("--current") + 1].split(",")
        args = [a for a in args if a != sys.argv[sys.argv.index("--current") + 1]]
    path = args[0] if args else DEFAULT_JSON
    with open(path, encoding="utf-8") as f:
        works = json.load(f)["works"]
    works.sort(key=lambda w: (0, current.index(w["id"])) if w["id"] in current else (1, 0))
    pb = PocketBase()
    parts = {}
    for n, work in enumerate(works):
        cards = cards_for(work)
        label = f"{work['work']}「{work['title']}」" + ("（授業中）" if work["id"] in current else "")
        pb.put_kv(f"deck:{DECK}:{n}", {
            "deck": DECK, "part": str(n), "from": n, "to": n, "by": "part",
            "cards": cards, "builtAt": int(time.time() * 1000),
        })
        parts[str(n)] = {"from": n, "to": n, "by": "part", "count": len(cards), "label": label,
                         "sections": [s for s in SECTIONS if any(c["section"] == s for c in cards)],
                         "source_id": work["id"]}
        print(f"{n} {work['id']}: {len(cards)} cards", flush=True)
    index = pb.kv("decks") or {}
    old = index.get(DECK) or {}
    for key in (old.get("parts") or {}):
        if key not in parts:
            pb.put_kv(f"deck:{DECK}:{key}", {"deck": DECK, "part": key, "cards": []})
    index[DECK] = {
        "title": "古文リーダー（学びのたね）", "subject": "古典", "style": "kobun",
        "source": "学びのたね kobun/texts", "current": current,
        "count": sum(p["count"] for p in parts.values()), "parts": parts,
        "updated": dt.datetime.now(JST).isoformat(timespec="seconds"),
    }
    pb.put_kv("decks", index)
    return 0


if __name__ == "__main__":
    sys.exit(main())
