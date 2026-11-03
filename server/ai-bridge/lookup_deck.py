#!/usr/bin/env python3
"""アプリで調べた英単語・熟語を、フラッシュカードの束 `lookup`(調べた英単語)にする。

入力: アプリがノートの文字を「調べる」「翻訳」したときに書く kv `lookupWord:{語}`
      ({word, context(その語が出てきた行), at, date, count})。
意味: 新しい語だけ Claude(Haiku、道具なし)に、その文での意味・品詞・語法と文の訳を付けてもらい、
      ~/printnote-ai/lookup/meanings.json にためる(同じ語は二度聞かない)。
出力: kv `deck:lookup:{YYYYMM}`(調べた月ごとの部分)と、目次の kv `decks` の `lookup`。
      カードの dueFrom は調べた次の日にして、次の日から「今日の復習」に出す。

grade_job.py が10分ごとに呼ぶ(新しい語がなければ Claude は使わない)。
  python3 lookup_deck.py [--dry-run]
"""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import sys
import time
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PocketBase, parse_json  # noqa: E402

DECK = "lookup"
STORE = os.path.expanduser("~/printnote-ai/lookup/meanings.json")
MODEL = os.environ.get("LOOKUP_MODEL", "haiku")
BATCH = 25


def lookup_rows(pb: PocketBase) -> list[dict]:
    """kv の lookupWord:* を全部(200件ずつ)。"""
    rows, page = [], 1
    while True:
        q = {"perPage": "200", "page": str(page), "skipTotal": "1", "sort": "created",
             "filter": 'key ~ "lookupWord:" && deleted != true'}
        code, data = pb._call("GET", f"/api/collections/kv/records?{urllib.parse.urlencode(q)}")
        items = data.get("items", []) if code == 200 else []
        rows += items
        if len(items) < 200:
            return rows
        page += 1


def load_store() -> dict:
    try:
        with open(STORE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return {}


def meanings_prompt(words: list[dict]) -> str:
    listing = "\n".join(
        f"- {w['word']}" + (f"  (文: {w['context']})" if w.get("context") else "") for w in words)
    return f"""高校2年生が英文を読んでいて、意味が分からずに調べた英単語・熟語です(「文」はその語が出てきた行。
スキャンの読み取りなので誤字があることがあります)。暗記カードにするので、1語ずつ次を書いてください。
- meaning: その文での意味を先に、ほかの主な意味があれば「/」で続ける(合わせて3つまで、日本語で短く)。
- pos: 品詞(熟語なら「熟語」)。
- point: 覚え方の助けになる語法・よく出る形・派生語・反意語など(1行、無ければ空)。
- ja: 「文」の自然な和訳(文が無い・読み取れないときは空)。
英語の語句として成り立たないもの(読み取りの崩れ・固有名詞だけ)は、その語を null にする。
次のJSONだけを出力する(キーは下の語のまま):
{{"words": {{"consider": {{"meaning": "…", "pos": "動詞", "point": "…", "ja": "…"}}}}}}

{listing}
"""


def ask_meanings(words: list[dict], dry_run: bool) -> dict:
    import deck_job  # Claude の軽い呼び出し(道具なし・短いシステム指示)を使う。

    out = {}
    for i in range(0, len(words), BATCH):
        batch = words[i:i + BATCH]
        if dry_run:
            print(meanings_prompt(batch)[:800])
            continue
        data = parse_json(deck_job.run_claude(meanings_prompt(batch), None, timeout=600, model=MODEL))
        got = data.get("words") if isinstance(data.get("words"), dict) else {}
        for w in batch:
            # null(英語として成り立たない)も覚えて、二度聞かない。
            out[w["word"]] = got.get(w["word"]) if w["word"] in got else None
    return out


def next_day(date: str) -> str:
    try:
        d = dt.date.fromisoformat(date)
    except ValueError:
        d = dt.datetime.now(JST).date()
    return (d + dt.timedelta(days=1)).isoformat()


def card_for(w: dict, m: dict) -> dict:
    context = w.get("context") or ""
    ja = m.get("ja") or ""
    count = int(w.get("count") or 1)
    return {
        "id": f"{DECK}:{w['word']}", "no": "", "page": 0,
        "section": f"{w['date']} に調べた" + (f"(×{count})" if count > 1 else ""),
        "kind": "word",
        "front": w["word"] + (f"\n\n{context}" if context else ""),
        "choices": [], "answer": m.get("meaning") or "",
        "point": " ・ ".join(p for p in (m.get("pos") or "", m.get("point") or "") if p),
        "ja": f"{context} / {ja}" if context and ja else "",
        "dueFrom": next_day(w["date"]),
    }


def main() -> int:
    dry_run = "--dry-run" in sys.argv
    pb = PocketBase()
    words: dict[str, dict] = {}
    for row in lookup_rows(pb):
        data = row.get("data") if isinstance(row.get("data"), dict) else {}
        word = str(data.get("word") or "").strip().lower()
        if not word:
            continue
        old = words.get(word)
        # 端末ごとに同じ語が来たら、回数は多いほう、文と日付は新しいほう。
        if old is None or int(data.get("at") or 0) > int(old.get("at") or 0):
            words[word] = {**data, "word": word,
                           "count": max(int(data.get("count") or 1), int((old or {}).get("count") or 1)),
                           "date": str(data.get("date") or "")[:10] or dt.datetime.now(JST).date().isoformat()}
    store = load_store()
    new = [w for w in words.values() if w["word"] not in store]
    if new:
        store.update(ask_meanings(new, dry_run))
        if dry_run:
            return 0
        os.makedirs(os.path.dirname(STORE), exist_ok=True)
        with open(STORE, "w", encoding="utf-8") as f:
            json.dump(store, f, ensure_ascii=False, indent=1)
    parts: dict[str, list[dict]] = {}
    for w in sorted(words.values(), key=lambda w: (w["date"], w["word"])):
        m = store.get(w["word"])
        if not isinstance(m, dict) or not m.get("meaning"):
            continue
        parts.setdefault(w["date"][:7].replace("-", ""), []).append(card_for(w, m))
    index = pb.kv("decks") or {}
    old = index.get(DECK) or {}
    fingerprint = hashlib.sha1(
        json.dumps(parts, ensure_ascii=False, sort_keys=True).encode()).hexdigest()
    if old.get("fingerprint") == fingerprint:
        return 0
    # なくなった月の部分は空にする(語を消したとき)。
    for part in old.get("parts") or {}:
        if part not in parts:
            pb.put_kv(f"deck:{DECK}:{part}", {"deck": DECK, "part": part, "cards": []})
    if not parts:
        if DECK in index:
            del index[DECK]
            pb.put_kv("decks", index)
        return 0
    for part, cards in parts.items():
        pb.put_kv(f"deck:{DECK}:{part}", {
            "deck": DECK, "part": part, "from": int(part), "to": int(part), "by": "month",
            "cards": cards, "builtAt": int(time.time() * 1000),
        })
    index[DECK] = {
        "title": "調べた英単語", "subject": "英語", "style": "words",
        "source": "アプリで調べた語(kv lookupWord:*)", "fingerprint": fingerprint,
        "count": sum(len(c) for c in parts.values()),
        "parts": {p: {"from": int(p), "to": int(p), "by": "month", "count": len(c),
                      "label": f"{p[:4]}年{int(p[4:])}月"} for p, c in sorted(parts.items())},
        "updated": dt.datetime.now(JST).isoformat(timespec="seconds"),
    }
    pb.put_kv("decks", index)
    print(f"lookup: {index[DECK]['count']} cards ({len(new)} new words)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
