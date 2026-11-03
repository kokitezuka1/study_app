#!/usr/bin/env python3
"""英文和訳の練習を、問題ノート(assignments、kind=translation)にする。

1日1セット(PER_SET 題)。前のセットをまだ解いていなければ新しく作らない(たまらないように)。
英文は ~/printnote-ai/translation/bank.json にためておき、使っていないものが少なくなったら
Claude に新しく作ってもらう(最初は translation_seed.json の12題)。難しさのめやすは、
本人が苦戦した「A few months ago, I went to Princeton University to see what the young people
who want to be running our country in a few decades are like.」(入試の標準〜やや難)。

ノートは1題1ページ(ページの区切りは \\f。アプリの textPages が区切る)で、下が手書きの欄。
提出すると grade_job.py が10点満点の部分点で採点する(content.items の訳例・ポイントと照らす)。

  python3 translation_job.py [--dry-run] [--force]
"""

from __future__ import annotations

import datetime as dt
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PocketBase, parse_json, record_id  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
BANK = os.path.expanduser("~/printnote-ai/translation/bank.json")
SEED = os.path.join(HERE, "translation_seed.json")
PER_SET = 3
LOW_WATER = PER_SET * 2
EXAMPLE = ("A few months ago, I went to Princeton University to see what the young people "
           "who want to be running our country in a few decades are like.")


def load_bank() -> dict:
    try:
        with open(BANK, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        pass
    with open(SEED, encoding="utf-8") as f:
        seed = json.load(f)
    return {"items": [dict(item, id=f"s{n:03d}", used="") for n, item in enumerate(seed, 1)]}


def save_bank(bank: dict) -> None:
    os.makedirs(os.path.dirname(BANK), exist_ok=True)
    with open(BANK + ".tmp", "w", encoding="utf-8") as f:
        json.dump(bank, f, ensure_ascii=False, indent=1)
    os.replace(BANK + ".tmp", BANK)


GENERATE_PROMPT = """高校2年生が大学入試の英文和訳を練習するための英文を、新しく{n}題作ってください。

難しさのめやす(この文で本人が苦戦した。これと同じくらい〜少し難しいもの):
{example}

条件:
- 1文で18〜40語。自然な英語で、エッセイ・新聞・評論・随筆にありそうな内容(話題はばらばらに)。
- 和訳で差がつく構文を1〜2個ふくめる: 関係詞(what・前置詞＋関係代名詞・非制限用法)、間接疑問、
  形式主語・形式目的語、強調構文、分詞構文、倒置、比較(the 比較級・no more than など)、仮定法、
  無生物主語、同格の that、省略・代動詞、not A but B など。毎題同じ構文にしない。
- 単語は高校で習う範囲。難しい語があれば notes に「語：意味」で書く。
- ja は、採点の基準にする自然で正確な訳例(直訳しすぎず、意訳しすぎない)。
- points は、採点で見るポイント(構文の取り方と訳し方)を2〜4個、「英語の部分：説明」の形で。
- tag は主な構文の名前(短く)。
- 次の英文と同じ・よく似たものは作らない:
{used}

次のJSONだけを出力する(前置き不要):
{{"items": [{{"en": "英文", "ja": "訳例", "tag": "構文", "points": ["..."], "notes": []}}]}}
"""


def _valid(item: dict, known: set[str]) -> bool:
    en = str(item.get("en") or "").strip()
    words = len(en.split())
    return (16 <= words <= 45 and en.lower() not in known and bool(str(item.get("ja") or "").strip())
            and isinstance(item.get("points"), list) and len(item["points"]) >= 2)


def refill(bank: dict, n: int = 10) -> int:
    """使っていない英文が少なければ、Claude に作ってもらって足す。足した数を返す。"""
    import bridge

    known = {str(i.get("en", "")).strip().lower() for i in bank["items"]}
    used = "\n".join(f"- {i['en']}" for i in bank["items"][-40:])
    text = bridge.call_claude([], lambda _paths: GENERATE_PROMPT.format(
        n=n, example=EXAMPLE, used=used), timeout=600)
    items = parse_json(text).get("items") or []
    added = 0
    next_no = len(bank["items"]) + 1
    for item in items:
        if not isinstance(item, dict) or not _valid(item, known):
            continue
        known.add(item["en"].strip().lower())
        bank["items"].append({
            "id": f"g{dt.datetime.now(JST):%y%m%d}-{next_no:03d}", "en": item["en"].strip(),
            "ja": str(item["ja"]).strip(), "tag": str(item.get("tag") or "").strip(),
            "points": [str(p) for p in item["points"]][:4],
            "notes": [str(p) for p in item.get("notes") or []][:4], "used": ""})
        next_no += 1
        added += 1
    return added


def problems_markdown(items: list[dict]) -> str:
    pages = []
    for n, item in enumerate(items, 1):
        lines = [f"# ({n})", ""]
        if n == 1:
            lines += ["次の英文を、自然な日本語に訳しなさい。", ""]
        lines += [item["en"], ""]
        if item.get("notes"):
            lines += ["（注）" + "　".join(item["notes"]), ""]
        lines += ["訳："]
        pages.append("\n".join(lines))
    return "\n\f\n".join(pages)


def answers_markdown(items: list[dict]) -> str:
    out = []
    for n, item in enumerate(items, 1):
        out += [f"# ({n}) {item.get('tag', '')}", "", item["en"], "", "【訳例】", item["ja"], "",
                "【ポイント】"] + [f"- {p}" for p in item["points"]] + [""]
    return "\n".join(out)


def pending(pb: PocketBase) -> list[dict]:
    return [r for r in pb.list("assignments", 'deleted != true && kind = "translation"', per_page=20)
            if r.get("status") in ("new", "in_progress")]


def make_set(pb: PocketBase, today: dt.date, dry_run: bool = False, force: bool = False) -> str | None:
    """今日のセットを作る。作ったら assignment_id を返す。"""
    if not force and pending(pb):
        print("前のセットがまだ終わっていないので作らない")
        return None
    aid = f"translation_{today.isoformat()}"
    if not force and pb.get("assignments", record_id("a:" + aid)):
        return None
    bank = load_bank()
    if sum(1 for i in bank["items"] if not i.get("used")) < LOW_WATER and not dry_run:
        try:
            print(f"英文を足した: {refill(bank)}")
        except Exception as error:  # noqa: BLE001 - 残りで作る。次の回にまた足す
            print(f"refill failed: {error}", file=sys.stderr)
    items = [i for i in bank["items"] if not i.get("used")][:PER_SET]
    if not items:
        print("使える英文が無い", file=sys.stderr)
        return None
    title = f"英文和訳 {today.month}/{today.day}（{len(items)}題）"
    print(f"{aid}: {[i['id'] for i in items]}")
    if dry_run:
        print(problems_markdown(items))
        return aid
    pb.upsert("assignments", record_id("a:" + aid), {
        "assignment_id": aid, "kind": "translation", "subject": "英語", "title": title,
        "for_date": today.isoformat(), "due": "",
        "source": {"ranges": ["英文和訳"], "translation_ids": [i["id"] for i in items]},
        "status": "new", "problem_key": "", "answer_key": "",
        "content": {
            "problems_markdown": problems_markdown(items),
            "answers_markdown": answers_markdown(items),
            "items": [{"no": f"({n})", "en": i["en"], "ja": i["ja"], "tag": i.get("tag", ""),
                       "points": i["points"]} for n, i in enumerate(items, 1)],
        },
        "deleted": False, "device": "server", "edited": int(time.time() * 1000),
    })
    for i in items:
        i["used"] = today.isoformat()
    save_bank(bank)
    return aid


def main() -> int:
    pb = PocketBase()
    today = dt.datetime.now(JST).date()
    made = make_set(pb, today, dry_run="--dry-run" in sys.argv, force="--force" in sys.argv)
    print(f"made: {made}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
