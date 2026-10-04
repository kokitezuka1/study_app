#!/usr/bin/env python3
"""英単語ターゲット1900の単語一覧に、単語ごとのオリジナルの例文と和訳を付ける。

入力: ~/printnote-ai/target/words.json([{no, word, meaning}]、単語一覧のPDFから取り出したもの)
出力: ~/printnote-ai/target/examples.json({番号: {example, ja}})。途中から続けられる。

100語ずつ Claude(Sonnet)に頼む。本の例文は写さず、高校生向けの自然な文を新しく作る。
Claude の利用上限に当たったらその回は止める。Claude を呼ぶたびに朝ルーチンのロックを取る。

使い方: target_examples.py [--limit 回数]
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import parse_json, run_claude  # noqa: E402
from deck_job import DECK_MODEL, RateLimited, run_lock  # noqa: E402

DIR = os.path.expanduser("~/printnote-ai/target")
WORDS = os.path.join(DIR, "words.json")
OUT = os.path.join(DIR, "examples.json")
BATCH = 100


def prompt(batch: list[dict]) -> str:
    listing = "\n".join(f"{w['no']}\t{w['word']}\t{w['meaning']}" for w in batch)
    return f"""高校生が英単語を覚えるための例文を作ってください。下の各単語(番号・単語・意味)について、
- 単語を、意味の欄のいちばん初めの意味で使った、自然な英文を1つ作る(7〜14語ほど、高校生に分かる語彙で)。
- 市販の単語帳の例文は写さず、新しく作る。単語は辞書形のままでなくてよい(活用・複数形は可)。
- その英文の自然な和訳を付ける。
次のJSONだけを出力する(前置き不要):
{{"items": [{{"no": 1, "example": "英文", "ja": "和訳"}}]}}

{listing}
"""


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--limit", type=int, default=0, help="Claude を呼ぶ回数の上限")
    args = parser.parse_args()

    words = json.load(open(WORDS, encoding="utf-8"))
    done: dict[str, dict] = {}
    if os.path.exists(OUT):
        done = json.load(open(OUT, encoding="utf-8"))
    calls = 0
    for i in range(0, len(words), BATCH):
        batch = [w for w in words[i:i + BATCH] if str(w["no"]) not in done]
        if not batch:
            continue
        if args.limit and calls >= args.limit:
            break
        calls += 1
        try:
            with run_lock():
                answer = run_claude(prompt(batch), None, timeout=1200, model=DECK_MODEL)
        except RuntimeError as error:
            if re.search(r"429|limit", str(error)):
                print(f"Claude の利用上限に当たったので止めます: {str(error)[-200:]}",
                      file=sys.stderr, flush=True)
                break
            print(f"{batch[0]['no']}- failed: {error}", file=sys.stderr, flush=True)
            continue
        try:
            items = parse_json(answer).get("items") or []
        except Exception as error:  # noqa: BLE001
            print(f"{batch[0]['no']}- bad answer: {error}", file=sys.stderr, flush=True)
            continue
        wanted = {w["no"] for w in batch}
        added = 0
        for item in items:
            try:
                no = int(item.get("no"))
            except (TypeError, ValueError):
                continue
            example = str(item.get("example") or "").strip()
            ja = str(item.get("ja") or "").strip()
            if no in wanted and example and ja:
                done[str(no)] = {"example": example[:300], "ja": ja[:300]}
                added += 1
        tmp = OUT + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(done, f, ensure_ascii=False)
        os.replace(tmp, OUT)
        print(f"{batch[0]['no']}-{batch[-1]['no']}: {added}/{len(batch)}", flush=True)
    print(f"done {len(done)}/{len(words)}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
