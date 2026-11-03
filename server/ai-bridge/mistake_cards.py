"""採点で×だった問題を、フラッシュカード(教科ごとの「間違えた問題」の束)に入れる。

短い答えで確かめられる問題はカードにして、アプリの FSRS で出し直す(次の日から)。
計算・記述のように手で解き直したい問題は、今までどおり復習ノート(review_cycle.py)で出す。

束は `miss-<教科のsha1先頭6桁>`、部分は月ごと(`202610`)。kv の形は deck_job.py と同じ
(契約は ~/SERVER.md 3.2)。
"""

from __future__ import annotations

import datetime as dt
import hashlib
import re

# 解き直しを手で書いたほうがよい教科(答えが短くても途中式が大事)。
CALC_SUBJECTS = re.compile(r"数学|数[ⅠⅡⅢAB12]|算数|化学|物理")


def deck_id(subject: str) -> str:
    return "miss-" + hashlib.sha1((subject or "その他").encode()).hexdigest()[:6]


def suits_card(subject: str, item: dict) -> bool:
    """カードで出し直すのに向くか(短い答えで、計算の教科でない)。"""
    if item.get("no_card"):
        return False
    question = str(item.get("question") or "").strip()
    answer = str(item.get("answer") or "").strip()
    if not question or not answer:
        return False
    if CALC_SUBJECTS.search(subject or ""):
        return False
    return len(answer) <= 80 and len(question) <= 1500


def add(pb, assignment: dict, items: list[dict], today: dt.date) -> int:
    """×の問題をカードにする。入れた枚数を返す。"""
    import deck_job  # 予定づくり・採点から呼ぶので、使うときに読み込む

    subject = str(assignment.get("subject") or "その他")
    deck = deck_id(subject)
    part = today.strftime("%Y%m")
    key = f"deck:{deck}:{part}"
    stored = pb.kv(key) or {}
    cards = {c["id"]: c for c in stored.get("cards") or [] if isinstance(c, dict) and c.get("id")}
    title = str(assignment.get("title") or assignment.get("assignment_id") or "")
    added = 0
    for item in items:
        no = str(item.get("no", "")).strip()
        cid = f"{deck}:{assignment.get('assignment_id')}#{no}"
        old = cards.get(cid)
        cards[cid] = {
            "id": cid,
            "no": no,
            "page": 0,
            "section": title[:80],
            "kind": "qa",
            "front": str(item.get("question") or "").strip()[:1500],
            "choices": [],
            "answer": str(item.get("answer") or "").strip()[:600],
            "point": str(item.get("comment") or "").strip()[:800],
            "ja": str(item.get("tag") or "").strip()[:60],
            # 間違えた次の日から、今日の復習に入れる。
            "dueFrom": (old or {}).get("dueFrom") or (today + dt.timedelta(days=1)).isoformat(),
            "added": (old or {}).get("added") or today.isoformat(),
        }
        added += old is None
    meta = {"title": f"間違えた問題（{subject}）", "style": "qa", "subject": subject,
            "book": False, "source": "採点", "mistakes": True}
    deck_job.save_part(pb, deck, meta, part, list(cards.values()),
                       {"from": int(part), "to": int(part), "by": "month",
                        "label": f"{today.year}年{today.month}月"})
    return added
