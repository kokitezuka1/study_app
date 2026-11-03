#!/usr/bin/env python3
"""Googleカレンダーを「iCal 形式の非公開アドレス」から直接読む(Claudeを使わない)。

アドレスは ~/.config/printnote-calendar/ics-urls に1行1件(秘密。画面・ログに出さない)。
日本の祝日は公開のアドレスを使う。

- `calendar_text(today)`: 予定づくり(agenda_job)に渡す、1件1行の予定の一覧。
  今日は全部、明日から14日先までは時間割の授業以外。小テスト・考査は説明の範囲も添える。
- `poll`(5分ごとの timer): 読み直して前回と比べ、変わっていれば予定づくり用の控え
  (calendar-cache.json)を新しくし、小テストの範囲(testRanges)とコネクトの問題ノートを
  作り直す。変わったことは calendar-changes.log に書く。

  python3 ics_calendar.py poll | text [YYYY-MM-DD]
"""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import re
import sys
import time
import urllib.request
from zoneinfo import ZoneInfo

from dateutil.rrule import rrulestr

JST = ZoneInfo("Asia/Tokyo")
HOME = os.path.expanduser("~")
URLS = os.path.join(HOME, ".config", "printnote-calendar", "ics-urls")
HOLIDAYS = ("https://calendar.google.com/calendar/ical/"
            "ja.japanese%23holiday%40group.v.calendar.google.com/public/basic.ics")
STATE = os.path.join(HOME, "printnote-ai", "calendar-ics.json")
CHANGES = os.path.join(HOME, "printnote-ai", "calendar-changes.log")
CAL_CACHE = os.path.join(HOME, "printnote-ai", "calendar-cache.json")
CLASSES_STATE = os.path.join(HOME, "printnote-ai", "school-classes.json")
QUIZ = re.compile(r"小テスト|確認テスト|考査|中テスト|📝")


def _urls() -> list[str]:
    try:
        with open(URLS, encoding="utf-8") as f:
            urls = [ln.strip() for ln in f if ln.strip().startswith("https://")]
    except OSError:
        return []
    return urls + [HOLIDAYS] if urls else []


def available() -> bool:
    return bool(_urls())


def _fetch(url: str) -> str:
    with urllib.request.urlopen(url, timeout=30) as r:
        return r.read().decode("utf-8", "replace")


def _unfold(text: str) -> list[str]:
    lines: list[str] = []
    for raw in text.replace("\r\n", "\n").split("\n"):
        if raw.startswith((" ", "\t")) and lines:
            lines[-1] += raw[1:]
        else:
            lines.append(raw)
    return lines


def _unescape(v: str) -> str:
    return (v.replace("\\n", "\n").replace("\\N", "\n").replace("\\,", ",")
            .replace("\\;", ";").replace("\\\\", "\\"))


def _when(name_params: str, value: str) -> tuple[dt.datetime | dt.date, bool]:
    """DTSTART などの値。(日時 or 日付, 終日か)。日時はJSTにそろえる。"""
    if "VALUE=DATE" in name_params and "T" not in value:
        return dt.datetime.strptime(value[:8], "%Y%m%d").date(), True
    if value.endswith("Z"):
        t = dt.datetime.strptime(value, "%Y%m%dT%H%M%SZ").replace(tzinfo=dt.timezone.utc)
        return t.astimezone(JST), False
    m = re.search(r"TZID=([^;:]+)", name_params)
    tz = ZoneInfo(m.group(1)) if m else JST
    t = dt.datetime.strptime(value[:15], "%Y%m%dT%H%M%S").replace(tzinfo=tz)
    return t.astimezone(JST), False


def parse(text: str, calname: str | None = None) -> list[dict]:
    """VEVENT を、繰り返しを展開する前の形で読む。"""
    events: list[dict] = []
    cur: dict | None = None
    name = calname or ""
    for line in _unfold(text):
        if line.startswith("X-WR-CALNAME:") and not calname:
            name = _unescape(line.split(":", 1)[1])
        if line == "BEGIN:VEVENT":
            cur = {"exdates": []}
            continue
        if line == "END:VEVENT" and cur is not None:
            cur["calendar"] = name
            events.append(cur)
            cur = None
            continue
        if cur is None or ":" not in line:
            continue
        key, value = line.split(":", 1)
        base = key.split(";", 1)[0]
        if base == "SUMMARY":
            cur["summary"] = _unescape(value)
        elif base == "DESCRIPTION":
            cur["description"] = _unescape(value)
        elif base == "UID":
            cur["uid"] = value
        elif base == "STATUS":
            cur["status"] = value
        elif base in ("DTSTART", "DTEND"):
            when, all_day = _when(key, value)
            cur[base.lower()] = when
            if base == "DTSTART":
                cur["all_day"] = all_day
        elif base == "RRULE":
            cur["rrule"] = value
        elif base == "EXDATE":
            for v in value.split(","):
                cur["exdates"].append(_when(key, v)[0])
        elif base == "RECURRENCE-ID":
            cur["recurrence_id"] = _when(key, value)[0]
    return events


def _day(v: dt.datetime | dt.date) -> dt.date:
    return v.date() if isinstance(v, dt.datetime) else v


def expand(events: list[dict], start: dt.date, end: dt.date) -> list[dict]:
    """[start, end] の日に起きる予定(繰り返しを展開し、変更・取り消しを反映)。"""
    overrides = {(e["uid"], e["recurrence_id"]): e for e in events
                 if e.get("uid") and e.get("recurrence_id") is not None}
    out = []
    for e in events:
        if "dtstart" not in e or e.get("recurrence_id") is not None:
            continue
        s, en = e["dtstart"], e.get("dtend") or e["dtstart"]
        starts = [s]
        if e.get("rrule"):
            # 繰り返しは、日本時間の「時計の時刻」(タイムゾーンなし)で展開してから戻す。
            timed = isinstance(s, dt.datetime)
            base = s.replace(tzinfo=None) if timed else dt.datetime.combine(s, dt.time())
            rule = re.sub(
                r"UNTIL=(\d{8})(T\d{6})?(Z)?",
                lambda m: "UNTIL=" + (
                    dt.datetime.strptime(m.group(1) + m.group(2), "%Y%m%dT%H%M%S")
                    .replace(tzinfo=dt.timezone.utc if m.group(3) else JST)
                    .astimezone(JST).strftime("%Y%m%dT%H%M%S")
                    if m.group(2) else m.group(1) + "T235959"),
                e["rrule"])
            lo = dt.datetime.combine(start, dt.time())
            hi = dt.datetime.combine(end, dt.time(23, 59, 59))
            try:
                occ = rrulestr(rule, dtstart=base).between(lo, hi, inc=True)
            except (ValueError, TypeError):
                occ = [base]
            ex = {_day(x) for x in e["exdates"]}
            starts = [o.replace(tzinfo=JST) if timed else o.date()
                      for o in occ if o.date() not in ex]
        for st in starts:
            ov = overrides.get((e.get("uid"), st)) if e.get("uid") else None
            item = ov or e
            if item.get("status") == "CANCELLED":
                continue
            s2 = item["dtstart"] if ov else st
            dur = (en - s) if not ov else ((ov.get("dtend") or ov["dtstart"]) - ov["dtstart"])
            e2 = s2 + dur
            first, last = _day(s2), _day(e2)
            if e.get("all_day") and last > first:
                last -= dt.timedelta(days=1)  # 終日の終わりは翌日を指す
            if last < start or first > end:
                continue
            out.append({"summary": item.get("summary", "(無題)"),
                        "description": item.get("description", ""),
                        "calendar": e["calendar"], "start": s2, "end": e2,
                        "all_day": bool(e.get("all_day")), "first": first, "last": last})
    out.sort(key=lambda x: (x["first"], x["all_day"] is False,
                            x["start"] if isinstance(x["start"], dt.datetime) else dt.datetime.min.replace(tzinfo=JST)))
    return out


def load_events() -> list[dict]:
    events: list[dict] = []
    for url in _urls():
        cal = "日本の祝日" if url == HOLIDAYS else None
        try:
            events += parse(_fetch(url), cal)
        except Exception as error:  # noqa: BLE001 - 祝日などが読めなくても続ける
            if url != HOLIDAYS:
                raise
            print(f"holidays failed: {type(error).__name__}", file=sys.stderr)
    return events


def _is_timetable(e: dict) -> bool:
    """時間割から自動で入れた授業の予定(小テストを書き込んだものは除く)。"""
    return "時間割PDF" in e["description"] and "📝" not in e["summary"]


def lines_for(events: list[dict], today: dt.date, days: int = 14) -> list[str]:
    out = []
    for e in expand(events, today, today + dt.timedelta(days=days)):
        for d in ([today] if e["first"] <= today <= e["last"] else []) + \
                 ([e["first"]] if e["first"] > today else []):
            if d != today and _is_timetable(e):
                continue
            when = "" if e["all_day"] else \
                f" {e['start']:%H:%M}-{e['end']:%H:%M}"
            line = f"{d.isoformat()}{when} {e['summary']}({e['calendar']})"
            if QUIZ.search(e["summary"]) and e["description"]:
                note = re.sub(r"\s+", " ", e["description"])[:160]
                line += f" ／説明: {note}"
            out.append(line)
    return out


def class_periods(events: list[dict], today: dt.date, days: int = 14) -> dict[str, list[list[str]]]:
    """日ごとの授業の時間(時間割から入れた授業。小テストを書き込んだ回も含む)。
    {"2026-10-30": [["08:50", "09:40", "数Ⅱ"], ...]}。アプリが授業中のノートを勉強時間に数えないために使う。"""
    out: dict[str, list[list[str]]] = {}
    for e in expand(events, today, today + dt.timedelta(days=days)):
        if e["all_day"] or "時間割PDF" not in e["description"]:
            continue
        title = re.sub(r"📝.*", "", e["summary"]).strip() or e["summary"]
        out.setdefault(e["first"].isoformat(), []).append(
            [f"{e['start']:%H:%M}", f"{e['end']:%H:%M}", title[:30]])
    for periods in out.values():
        periods.sort()
    return out


def publish_classes(events: list[dict], today: dt.date) -> None:
    """授業の時間を kv `schoolClasses` に置く(変わったときだけ書く)。"""
    days = class_periods(events, today)
    digest = hashlib.sha256(json.dumps(days, sort_keys=True).encode()).hexdigest()
    try:
        with open(CLASSES_STATE, encoding="utf-8") as f:
            if json.load(f).get("digest") == digest:
                return
    except (OSError, json.JSONDecodeError):
        pass
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import agenda_job
    agenda_job.PocketBase().put_kv("schoolClasses", {
        "days": days, "updated": dt.datetime.now(JST).isoformat(timespec="seconds")})
    with open(CLASSES_STATE + ".tmp", "w", encoding="utf-8") as f:
        json.dump({"digest": digest, "at": time.time()}, f)
    os.replace(CLASSES_STATE + ".tmp", CLASSES_STATE)


def calendar_text(today: dt.date) -> str | None:
    """予定づくり用の一覧。読めなければ None(Claudeで読む仕組みに任せる)。"""
    if not available():
        return None
    lines = lines_for(load_events(), today)
    return "\n".join(lines) if lines else "(この期間の予定はカレンダーに無い)"


def poll() -> int:
    """読み直して、変わっていれば控えと小テストの範囲・問題ノートを新しくする。"""
    if not available():
        return 0
    today = dt.datetime.now(JST).date()
    events = load_events()
    try:
        publish_classes(events, today)
    except Exception as error:  # noqa: BLE001 - 授業の時間が送れなくても、ほかは続ける
        print(f"publish classes failed: {error}", file=sys.stderr)
    window = lines_for(events, today - dt.timedelta(days=1), days=61)
    digest = hashlib.sha256("\n".join(window).encode()).hexdigest()
    try:
        with open(STATE, encoding="utf-8") as f:
            prev = json.load(f)
    except (OSError, json.JSONDecodeError):
        prev = {}
    text = "\n".join(lines_for(events, today))
    changed = prev.get("digest") != digest
    stale_cache = True
    try:
        with open(CAL_CACHE, encoding="utf-8") as f:
            stale_cache = json.load(f).get("text") != text
    except (OSError, json.JSONDecodeError):
        pass
    if stale_cache:
        tmp = CAL_CACHE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"date": today.isoformat(), "at": time.time(), "text": text,
                       "source": "ics"}, f, ensure_ascii=False)
        os.replace(tmp, CAL_CACHE)
    if changed:
        old = set(prev.get("lines") or [])
        new = set(window)
        stamp = dt.datetime.now(JST).strftime("%m/%d %H:%M")
        with open(CHANGES, "a", encoding="utf-8") as f:
            for ln in sorted(new - old):
                f.write(f"{stamp} + {ln[:200]}\n")
            for ln in sorted(old - new):
                f.write(f"{stamp} - {ln[:200]}\n")
        if prev:
            _on_change(text, today)
        with open(STATE + ".tmp", "w", encoding="utf-8") as f:
            json.dump({"digest": digest, "lines": window, "at": time.time()}, f, ensure_ascii=False)
        os.replace(STATE + ".tmp", STATE)
    return 0


def _on_change(text: str, today: dt.date) -> None:
    """小テストの範囲(testRanges)とコネクトの問題ノートを、新しい予定で作り直す(Claudeは使わない)。"""
    try:
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import agenda_job
        import connect_job
        pb = agenda_job.PocketBase()
        agenda_job.sync_calendar_test_ranges(pb, text, today)
        made = connect_job.sync(pb, text, today)
        if made:
            print(f"connect notes: {made}")
    except Exception as error:  # noqa: BLE001 - 次の回にまたやる
        print(f"on change failed: {error}", file=sys.stderr)


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "poll"
    if cmd == "text":
        day = dt.date.fromisoformat(sys.argv[2]) if len(sys.argv) > 2 else dt.datetime.now(JST).date()
        print(calendar_text(day) or "(アドレスが無い)")
        return 0
    return poll()


if __name__ == "__main__":
    sys.exit(main())
