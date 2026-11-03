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


def grade_prompt(row: dict, answer_pages: int = 0) -> str:
    content = row.get("content") or {}
    answers = content.get("answers_markdown") or ""
    problems = content.get("problems_markdown") or ""
    typed = typed_answers(row)
    if typed:
        # アプリのキーボードで答えたもの(題ごと、または全体で1つ)。画像は無い。
        intro = (f"高校生が問題ノート「{row.get('title') or row.get('assignment_id')}」({row.get('subject', '')})を解き、"
                 "キーボードで入力した答えを、下の「本人の答え」に載せています。\n問題ごとに採点してください。\n"
                 "- 本人の答えを正解と照らす。英作文・和訳・記述は、解答と言い回しが違っても文法と意味が正しければ正解。")
        mine = "## 本人の答え(キーボードで入力)\n" + "\n\n".join(
            f"### {no}\n{text or '(空欄)'}" for no, text in typed.items())
    else:
        intro = (f"添付は、高校生が問題ノート「{row.get('title') or row.get('assignment_id')}」({row.get('subject', '')})を\n"
                 "手書きで解いて提出したページの画像です(印刷された問題の上に、手書きの答えが書かれています)。\n"
                 "問題ごとに採点してください。\n- 手書きの答えを読み取り、正解と照らす。")
        mine = ""
    return f"""{intro}部分点は付けず、正解か不正解かで判定する。空欄は不正解。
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

{mine}
{f"## 解答のページ{chr(10)}添付の最後の{answer_pages}枚は、本の解答(答と略解)のページです(手書きの答案ではありません)。"
 + (content.get("answer_note") or "") if answer_pages else ""}
"""


def typed_answers(row: dict) -> dict:
    """アプリのキーボードで入力した訳(content.typed_answers)。題の番号 → 訳。"""
    out = {}
    for a in (row.get("content") or {}).get("typed_answers") or []:
        if isinstance(a, dict) and a.get("no"):
            out[str(a["no"])] = str(a.get("text") or "").strip()
    return out


def translation_prompt(row: dict) -> str:
    """英文和訳(translation_job.py)の採点: 1題10点の部分点。"""
    items = (row.get("content") or {}).get("items") or []
    typed = typed_answers(row)
    listing = "\n\n".join(
        f"### {i.get('no')}\n英文: {i.get('en')}\n訳例: {i.get('ja')}\n採点のポイント:\n"
        + "\n".join(f"- {p}" for p in i.get("points") or [])
        + (f"\n本人の訳(キーボードで入力): {typed.get(str(i.get('no'))) or '(空欄)'}" if typed else "")
        for i in items)
    if typed:
        intro = (f"高校生が英文和訳の問題「{row.get('title')}」を解き、キーボードで入力した訳を、"
                 "下の各題の「本人の訳」に載せています。大学入試の採点者として、1題10点で採点してください。")
        read = "本人の訳について、"
    else:
        intro = (f"添付は、高校生が英文和訳の問題ノート「{row.get('title')}」を手書きで解いて提出したページの画像です\n"
                 "(印刷された英文の下に、手書きの日本語訳が書かれています)。大学入試の採点者として、1題10点で採点してください。")
        read = "手書きの訳を読み取り、"
    return f"""{intro}
- {read}英文の構造(主語・動詞・修飾関係・構文)を正しく取れているか、語句の意味が正しいか、
  日本語として意味が通るかを見る。訳例と言い回しが違っても、意味と構造が正しければ減点しない。
- 減点の例: 構文の取り違え(-3〜-5)、修飾関係の誤り(-2〜-3)、語句の誤訳(-1〜-2)、訳し漏れ(-1〜-3)、
  不自然だが意味は通る日本語(-1)。空欄・ほとんど書いていないものは0点。
- comment は「7/10：」のように点数から始め、どこがなぜ減点か、どう直せばよいかを具体的に(本人の訳の該当部分を引用して)。
  満点なら良かった点を一言。
- correct は 8点以上なら true。question は英文そのまま、answer は訳例、tag は採点のポイントのうち
  間違えた構文(満点なら主な構文)。points に点数(整数)。
次のJSONだけを出力する(前置き不要):
{{"score": 合計点, "total": {10 * len(items)},
  "items": [{{"no": "(1)", "points": 7, "correct": false, "tag": "構文", "comment": "7/10：...",
             "question": "英文", "answer": "訳例"}}],
  "weak_tags": ["間違えた構文"]}}

## 問題・訳例・採点のポイント
{listing}
"""


def grade(pb: PocketBase, row: dict, today: dt.date) -> dict:
    import bridge  # AI中継の、画像つきで Claude を呼ぶ仕組みを使う。

    images = []
    for key in (row.get("answer_keys") or [])[:MAX_PAGES]:
        data = blob_bytes(pb, key)
        if data:
            images.append({"mediaType": "image/png",
                           "data": base64.b64encode(data).decode()})
    # キーボードで入力した答え(英文和訳・構文など)は、画像なしで答えの文字を採点する。
    typed = bool(typed_answers(row))
    if not images and not typed:
        raise RuntimeError("提出されたページ画像が見つかりません")
    # 本の解答のページ(コネクトなど。connect_job.py が置く)があれば、最後に添える。
    answer_pages = 0
    for key in ((row.get("content") or {}).get("answer_images") or [])[:6]:
        data = blob_bytes(pb, key)
        if data:
            images.append({"mediaType": "image/jpeg", "data": base64.b64encode(data).decode()})
            answer_pages += 1
    if row.get("kind") == "translation":
        prompt = translation_prompt(row)
    else:
        prompt = grade_prompt(row, answer_pages)
    text = bridge.call_claude(images, lambda _paths: prompt, timeout=900)
    result = parse_json(text)
    if not isinstance(result.get("items"), list):
        raise RuntimeError("採点の形が正しくありません")
    if row.get("kind") == "translation":
        # 訳は手で書き直して覚えるので、カードにはせず復習ノートで出し直す。
        for item in result["items"]:
            if isinstance(item, dict):
                item["no_card"] = True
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
        # アプリで調べた英単語を、カードの束「調べた英単語」にする(新しい語があるときだけ Haiku)。
        try:
            import lookup_deck
            lookup_deck.main()
        except Exception as error:  # noqa: BLE001 - 採点には影響させない
            print(f"lookup deck failed: {error}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
