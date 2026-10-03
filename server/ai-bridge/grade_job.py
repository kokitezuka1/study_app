#!/usr/bin/env python3
"""提出された問題(assignments の status=submitted)を採点する。

提出されたページ画像(問題と手書きの答えが重なったもの)を Claude に見せ、解答
(content.answers_markdown があればそれ)と照らして、問題ごとの正誤・弱点のタグ・
コメントを付ける。結果を result に書いて status=graded にし、×の問題は復習サイクル
(review_cycle.py)に入れる。契約は ~/SERVER.md 3.1。

アプリの「提出」(AI中継の /ai/grade)と、10分ごとのタイマーから動かす。
"""

from __future__ import annotations

import base64
import datetime as dt
import fcntl
import os
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PB, PocketBase, parse_json, record_id  # noqa: E402
import review_cycle  # noqa: E402

LOCK = os.path.expanduser("~/printnote-ai/grade.lock")
MAX_PAGES = 20


def blob_bytes(pb: PocketBase, key: str) -> bytes | None:
    rid = record_id("b:" + key)
    row = pb.get("blobs", rid)
    name = (row or {}).get("file")
    if not name:
        return None
    req = urllib.request.Request(f"{PB}/api/files/blobs/{rid}/{name}")
    req.add_header("X-Printnote-Key", pb.key)
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def grade_prompt(row: dict) -> str:
    content = row.get("content") or {}
    answers = content.get("answers_markdown") or ""
    problems = content.get("problems_markdown") or ""
    return f"""添付は、高校生が問題ノート「{row.get('title') or row.get('assignment_id')}」({row.get('subject', '')})を
手書きで解いて提出したページの画像です(印刷された問題の上に、手書きの答えが書かれています)。
問題ごとに採点してください。
- 手書きの答えを読み取り、正解と照らす。部分点は付けず、正解か不正解かで判定する。空欄は不正解。
- 解答が下にあればそれを正解とする。無ければ、問題から正しい答えを自分で求める。
- 各問題の question には、復習で同じ問題を出し直せるよう、問題文(選択肢・並べかえの語句を含む)を正確に書く。
- answer には正解、comment には間違えた理由やポイントを短く書く(正解なら空でよい)。
- tag は「語法」「時制」「古文単語」のような分野名。weak_tags は間違いの多かった分野。
次のJSONだけを出力する(前置き不要):
{{"score": 正解数, "total": 問題数,
  "items": [{{"no": "問題番号(ノートの番号どおり)", "correct": true, "tag": "分野", "comment": "",
             "question": "問題文", "answer": "正解"}}],
  "weak_tags": ["分野"]}}

{"## 問題(参考)" + chr(10) + problems[:20000] if problems else ""}

{"## 解答" + chr(10) + answers[:20000] if answers else ""}
"""


def grade(pb: PocketBase, row: dict, today: dt.date) -> dict:
    import bridge  # AI中継の、画像つきで Claude を呼ぶ仕組みを使う。

    images = []
    for key in (row.get("answer_keys") or [])[:MAX_PAGES]:
        data = blob_bytes(pb, key)
        if data:
            images.append({"mediaType": "image/png",
                           "data": base64.b64encode(data).decode()})
    if not images:
        raise RuntimeError("提出されたページ画像が見つかりません")
    text = bridge.call_claude(images, lambda _paths: grade_prompt(row), timeout=900)
    result = parse_json(text)
    if not isinstance(result.get("items"), list):
        raise RuntimeError("採点の形が正しくありません")
    result["graded_at"] = dt.datetime.now(JST).isoformat(timespec="seconds")
    return result


def main() -> int:
    os.makedirs(os.path.dirname(LOCK), exist_ok=True)
    with open(LOCK, "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("already grading")
            return 0
        pb = PocketBase()
        today = dt.datetime.now(JST).date()
        rows = pb.list("assignments", 'deleted != true && status = "submitted"',
                       sort="updated", per_page=20)
        for row in rows:
            aid = row.get("assignment_id")
            try:
                result = grade(pb, row, today)
            except Exception as error:  # noqa: BLE001 - 次の機会にもう一度
                print(f"grade {aid} failed: {error}", file=sys.stderr)
                continue
            pb.upsert("assignments", row["id"], {
                "result": result, "status": "graded", "device": "server",
                "edited": int(time.time() * 1000),
            })
            review_cycle.record_results(pb, row, result, today)
            print(f"graded {aid}: {result.get('score')}/{result.get('total')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
