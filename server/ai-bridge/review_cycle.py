"""間違えた問題の復習サイクル。

採点で×だった問題を、kv `reviewQueue` に問題文と正解ごと覚えておき、
1日後・3日後・7日後・14日後・30日後に出し直す(忘却曲線)。出し直しで正解すると
次の間隔へ進み、30日後も正解したら卒業。間違えたら最初(1日後)に戻す。

毎朝の予定づくりで、その日に出す問題を「復習」の問題ノート(assignments、kind=review)に
まとめる。どの問題番号がどの復習項目かは source.review_keys に残し、採点のときに使う。

短い答えで確かめられる問題(計算の教科以外)は、ここではなくフラッシュカードの
「間違えた問題」の束に入れる(mistake_cards.py)。ここに残るのは、手で解き直したい問題。
"""

from __future__ import annotations

import datetime as dt
import time

INTERVALS = [1, 3, 7, 14, 30]
MAX_PER_DAY = 15
QUEUE_KEY = "reviewQueue"


def _load(pb) -> dict:
    data = pb.kv(QUEUE_KEY) or {}
    data.setdefault("items", {})
    data.setdefault("mastered", 0)
    return data


def _save(pb, data: dict) -> None:
    pb.put_kv(QUEUE_KEY, data)


def record_results(pb, assignment: dict, result: dict, today: dt.date) -> None:
    """採点の結果を復習サイクルに反映する。"""
    data = _load(pb)
    items = data["items"]
    source = assignment.get("source") or {}
    review_keys = source.get("review_keys") if isinstance(source, dict) else None
    to_cards = []
    for item in result.get("items") or []:
        no = str(item.get("no", "")).strip()
        correct = bool(item.get("correct"))
        if isinstance(review_keys, dict):
            # 復習の問題ノート: 番号から復習項目を引いて、間隔を進める/戻す。
            key = review_keys.get(no)
            entry = items.get(key) if key else None
            if entry is None:
                continue
            entry.setdefault("history", []).append(
                {"date": today.isoformat(), "correct": correct})
            if correct:
                entry["stage"] = int(entry.get("stage", 0)) + 1
                if entry["stage"] >= len(INTERVALS):
                    items.pop(key, None)
                    data["mastered"] = int(data.get("mastered", 0)) + 1
                    continue
            else:
                entry["stage"] = 0
            entry["due"] = (today + dt.timedelta(days=INTERVALS[entry["stage"]])).isoformat()
            continue
        if correct:
            continue
        import mistake_cards  # 使うときに読み込む(deck_job を通して agenda_job を使うため)
        if mistake_cards.suits_card(str(assignment.get("subject") or ""), item):
            to_cards.append(item)
            continue
        # 手で解き直す問題: ×だった問題を新しく覚える。
        key = f"{assignment.get('assignment_id')}#{no}"
        items[key] = {
            "key": key,
            "assignment_id": assignment.get("assignment_id"),
            "title": assignment.get("title") or "",
            "subject": assignment.get("subject") or "",
            "no": no,
            "question": str(item.get("question") or ""),
            "answer": str(item.get("answer") or ""),
            "tag": str(item.get("tag") or ""),
            "comment": str(item.get("comment") or ""),
            "stage": 0,
            "due": (today + dt.timedelta(days=INTERVALS[0])).isoformat(),
            "added": today.isoformat(),
            "history": [],
        }
    _save(pb, data)
    if to_cards:
        import mistake_cards
        mistake_cards.add(pb, assignment, to_cards, today)


def due_items(pb, today: dt.date) -> list[dict]:
    items = _load(pb)["items"].values()
    due = [i for i in items if str(i.get("due", "9999")) <= today.isoformat()
           and i.get("question")]
    due.sort(key=lambda i: (i.get("due", ""), i.get("subject", "")))
    return due[:MAX_PER_DAY]


def prepare_review_note(pb, today: dt.date, record_id) -> dict | None:
    """今日出し直す問題を、復習の問題ノートにまとめる(1日1つ)。作ったら概要を返す。"""
    aid = f"{today.isoformat()}_review"
    existing = pb.get("assignments", record_id("a:" + aid))
    due = due_items(pb, today)
    if existing and not existing.get("deleted"):
        keys = (existing.get("source") or {}).get("review_keys") or {}
        return {"assignment_id": aid, "count": len(keys),
                "subjects": sorted({i.get("subject", "") for i in due})}
    if not due:
        return None
    problems = [f"# 復習 {today.month}/{today.day}({len(due)}問)", "",
                "前に間違えた問題です。今度は解き切りましょう。", ""]
    answers = [f"# 復習 {today.month}/{today.day} 解答", ""]
    review_keys = {}
    for n, item in enumerate(due, start=1):
        review_keys[str(n)] = item["key"]
        origin = f"{item.get('subject', '')}・{item.get('title', '')} の {item.get('no', '')}"
        stage = int(item.get("stage", 0))
        problems += [f"## {n}.（{origin}・{stage + 1}回目の復習）", "", item["question"], "",
                     "解答：＿＿＿＿＿＿＿＿＿＿", ""]
        answers += [f"## {n}. {item.get('answer', '')}", ""]
        if item.get("comment"):
            answers += [f"前回のメモ: {item['comment']}", ""]
    pb.upsert("assignments", record_id("a:" + aid), {
        "assignment_id": aid, "kind": "review", "subject": "復習",
        "title": f"復習 {today.month}/{today.day}（{len(due)}問）",
        "for_date": today.isoformat(), "due": "",
        "source": {"review_keys": review_keys, "agenda": today.isoformat()},
        "status": "new",
        "content": {"problems_markdown": "\n".join(problems),
                    "answers_markdown": "\n".join(answers)},
        "deleted": False, "device": "server", "edited": int(time.time() * 1000),
    })
    return {"assignment_id": aid, "count": len(due),
            "subjects": sorted({i.get("subject", "") for i in due})}
