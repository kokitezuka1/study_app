#!/usr/bin/env python3
"""英単語ターゲット1900を、フラッシュカードの束 `target` にする(文字起こしを通さず、一覧から直接)。

入力: ~/printnote-ai/target/words.json と examples.json(target_examples.py が作る)
出力: kv `deck:target:{始まりの番号}`(100語ずつ)と、目次の kv `decks` の `target`。
カード: 表=単語、裏=意味・例文・和訳。番号で範囲を選べる(by="no")。
"""

from __future__ import annotations

import datetime as dt
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PocketBase  # noqa: E402

DIR = os.path.expanduser("~/printnote-ai/target")
PART = 100


def main() -> int:
    words = json.load(open(os.path.join(DIR, "words.json"), encoding="utf-8"))
    path = os.path.join(DIR, "examples.json")
    examples = json.load(open(path, encoding="utf-8")) if os.path.exists(path) else {}
    pb = PocketBase()
    parts = {}
    for i in range(0, len(words), PART):
        chunk = words[i:i + PART]
        start, end = chunk[0]["no"], chunk[-1]["no"]
        cards = []
        for w in chunk:
            ex = examples.get(str(w["no"])) or {}
            cards.append({
                "id": f"target:{w['no']}",
                "no": str(w["no"]),
                "page": 0,
                "section": f"No.{start}–{end}",
                "kind": "word",
                "front": w["word"],
                "choices": [],
                "answer": w["meaning"],
                "point": ex.get("example", ""),
                "ja": ex.get("ja", ""),
            })
        pb.put_kv(f"deck:target:{start}", {
            "deck": "target", "part": str(start), "from": start, "to": end, "by": "no",
            "cards": cards, "builtAt": int(time.time() * 1000),
        })
        parts[str(start)] = {"from": start, "to": end, "by": "no", "count": len(cards),
                             "noFrom": start, "noTo": end,
                             "label": f"No.{start}–{end}", "sections": []}
        print(f"target {start}-{end}: {len(cards)} cards "
              f"({sum(1 for c in cards if c['point'])} with examples)", flush=True)
    index = pb.kv("decks") or {}
    index["target"] = {
        "title": "ターゲット1900", "subject": "英語", "style": "words", "book": True,
        "source": "School/英語/英単語ターゲット1900 例文つき.pdf",
        "count": sum(p["count"] for p in parts.values()), "parts": parts,
        "updated": dt.datetime.now(JST).isoformat(timespec="seconds"),
    }
    pb.put_kv("decks", index)
    return 0


if __name__ == "__main__":
    sys.exit(main())
