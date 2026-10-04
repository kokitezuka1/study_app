#!/usr/bin/env python3
"""アプリ(プリントノート)での勉強を、Obsidian の Study Record の隣に書き出す。

書き出し先は `School/Study Record/プリントノート/YYYY.MM.DD.md`(このスクリプト専用のファイル。
朝ルーチンが書く Study Record 本体は書き換えない)。中身は、その日の予定とチェック、
ノートごとの勉強時間、暗記マーカーの復習、問題の結果、録音の要約の有無。
タイマーで定期的に動かす。中身が変わったときだけ書き直す。
"""

from __future__ import annotations

import datetime as dt
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, VAULT, PocketBase, diary_mtime  # noqa: E402

OUT_DIR = os.path.join(VAULT, "School", "Study Record", "プリントノート")


def minutes(seconds: float) -> str:
    m = int(round(seconds / 60))
    return f"{m // 60}時間{m % 60}分" if m >= 60 else f"{m}分"


def render(pb: PocketBase, day: dt.date) -> str | None:
    key = day.isoformat()
    agenda = pb.kv(f"agenda:{key}")
    checks = (pb.kv(f"agendaChecks:{key}") or {}).get("checked") or {}
    logs = [row.get("data") or {} for row in pb.list("kv", f'key ~ "studyLog:{key}:"')]
    graded = [row for row in pb.list("assignments", f'deleted != true && status = "graded"')
              if str((row.get("result") or {}).get("graded_at", ""))[:10] == key
              or str(row.get("updated", ""))[:10] == key]
    if not agenda and not logs and not graded:
        return None

    lines = [f"# {key} プリントノートの記録", "",
             "> アプリから自動で書き出しています(このファイルは手で編集しないでください)。", ""]

    if agenda:
        done = total = 0
        lines += ["## 今日の予定とチェック", ""]
        if agenda.get("summary"):
            lines += [f"方針: {agenda['summary']}", ""]
        diary = agenda.get("diary") or {}
        if isinstance(diary, dict) and diary.get("adjust"):
            lines += [f"日記から: {diary['adjust']}", ""]
        for block in agenda.get("blocks") or []:
            when = " ".join(x for x in (block.get("start"), block.get("end")) if x)
            lines.append(f"### {block.get('slot', '')}" + (f"（{when.replace(' ', '〜')}）" if when else ""))
            for item in block.get("items") or []:
                total += 1
                ok = item.get("id") in checks
                done += ok
                mins = f"（{item.get('minutes')}分）" if item.get("minutes") else ""
                lines.append(f"- [{'x' if ok else ' '}] {item.get('subject', '')}: {item.get('task', '')}{mins}")
            lines.append("")
        lines.insert(4, f"予定の達成: {done}/{total}")
        lines.insert(5, "")

    notes: dict[str, dict] = {}
    reviews: dict[str, dict] = {}
    recordings: list[str] = []
    cards: dict[str, dict] = {}
    manual: list[dict] = []
    for log in logs:
        manual += [m for m in log.get("manual") or [] if isinstance(m, dict)]
        for deck, c in (log.get("cards") or {}).items():
            cur = cards.setdefault(deck, {"subject": c.get("subject", ""), "recalled": 0, "again": 0,
                                          "seconds": 0})
            cur["recalled"] += int(c.get("recalled") or 0)
            cur["again"] += int(c.get("again") or 0)
            cur["seconds"] += float(c.get("seconds") or 0)
        for nid, n in (log.get("notes") or {}).items():
            cur = notes.setdefault(nid, {"title": n.get("title", ""), "subject": n.get("subject", ""), "seconds": 0})
            cur["seconds"] += float(n.get("seconds") or 0)
        for nid, r in (log.get("reviews") or {}).items():
            cur = reviews.setdefault(nid, {"title": r.get("title", ""), "correct": 0, "wrong": 0})
            cur["correct"] += int(r.get("correct") or 0)
            cur["wrong"] += int(r.get("wrong") or 0)
        recordings += [str(t) for t in log.get("recordings") or []]

    day_total = (sum(n["seconds"] for n in notes.values()) + sum(c["seconds"] for c in cards.values())
                 + sum(float(m.get("seconds") or 0) for m in manual))
    if day_total >= 60:
        lines += [f"今日の勉強時間: {minutes(day_total)}(ノート・カード・記録した分の合計)", ""]
    if manual:
        total = sum(float(m.get("seconds") or 0) for m in manual)
        lines += [f"## 記録した勉強時間（合計 {minutes(total)}）", ""]
        for m in sorted(manual, key=lambda x: str(x.get("at", ""))):
            how = "タイマー" if m.get("source") == "timer" else "手入力"
            what = m.get("title") or ""
            memo = f" — {m['memo']}" if m.get("memo") else ""
            lines.append(f"- {m.get('subject') or '教科なし'}{'「' + what + '」' if what else ''}: "
                         f"{minutes(float(m.get('seconds') or 0))}（{how}）{memo}")
        lines.append("")
    if notes:
        total = sum(n["seconds"] for n in notes.values())
        lines += [f"## ノートごとの勉強時間（合計 {minutes(total)}）", ""]
        by_subject: dict[str, float] = {}
        for n in notes.values():
            by_subject[n["subject"] or "その他"] = by_subject.get(n["subject"] or "その他", 0) + n["seconds"]
        lines.append("教科別: " + "、".join(f"{s} {minutes(v)}" for s, v in sorted(by_subject.items(), key=lambda x: -x[1])))
        lines.append("")
        for n in sorted(notes.values(), key=lambda x: -x["seconds"]):
            if n["seconds"] >= 60:
                lines.append(f"- {n['title']}（{n['subject'] or '教科なし'}）: {minutes(n['seconds'])}")
        lines.append("")
    if reviews:
        lines += ["## 暗記マーカーの復習", ""]
        for r in reviews.values():
            lines.append(f"- {r['title']}: 正解 {r['correct']} / 不正解 {r['wrong']}")
        lines.append("")
    if cards:
        total = sum(c["seconds"] for c in cards.values())
        lines += [f"## フラッシュカード（合計 {minutes(total)}）", ""]
        for deck, c in sorted(cards.items(), key=lambda x: -(x[1]["recalled"] + x[1]["again"])):
            n = c["recalled"] + c["again"]
            if n == 0:
                continue
            lines.append(f"- {deck}（{c['subject'] or '教科なし'}）: {n}枚・思い出せた {c['recalled']} / "
                         f"もう一度 {c['again']}（{minutes(c['seconds'])}）")
        lines.append("")
    if graded:
        lines += ["## 問題の結果", ""]
        for row in graded:
            res = row.get("result") or {}
            tags = "、".join(res.get("weak_tags") or [])
            lines.append(f"- {row.get('title') or row.get('assignment_id')}: {res.get('score')}/{res.get('total')}"
                         + (f"（弱点: {tags}）" if tags else ""))
        lines.append("")
    if recordings:
        lines += ["## 録音", ""] + [f"- {t}" for t in recordings] + [""]
    return "\n".join(lines).rstrip() + "\n"


def publish_diary_status(pb: PocketBase, today: dt.date) -> None:
    """前日・今日の日記の更新時刻をアプリへ知らせる(予定を作った後に日記が書き足されたら、
    アプリが「作り直す」を勧めるため)。変わったときだけ書く。"""
    updated = int(diary_mtime(today) * 1000)
    current = pb.kv("diaryStatus") or {}
    if current.get("date") == today.isoformat() and current.get("updatedAt") == updated:
        return
    pb.put_kv("diaryStatus", {"date": today.isoformat(), "updatedAt": updated})


def main() -> int:
    pb = PocketBase()
    now = dt.datetime.now(JST)
    try:
        publish_diary_status(pb, now.date())
    except Exception as error:  # noqa: BLE001 - 書き出しは続ける
        print(f"diary status failed: {error}", file=sys.stderr)
    days = [now.date()]
    if now.hour < 3:  # 夜中は前日分も仕上げる
        days.insert(0, now.date() - dt.timedelta(days=1))
    os.makedirs(OUT_DIR, exist_ok=True)
    for day in days:
        text = render(pb, day)
        if text is None:
            continue
        path = os.path.join(OUT_DIR, day.strftime("%Y.%m.%d") + ".md")
        try:
            with open(path, encoding="utf-8") as f:
                if f.read() == text:
                    continue
        except OSError:
            pass
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, path)
        print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
