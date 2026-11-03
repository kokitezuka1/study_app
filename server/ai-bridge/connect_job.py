#!/usr/bin/env python3
"""数学の問題集「コネクト 数学Ⅱ＋B」の小テスト範囲を、問題ノート(assignments)にする。

カレンダーの数学の小テスト(例「数学Ⅱ小テスト ／説明: コネクト280-305 291を除く」
「総数📝小テストConnect 1-27」)から範囲を読み、テストの日までの数日に分けて、
その問題が載った本のページ(画像)をPDFにした問題ノートを作る。採点用に、
本の「答と略解」の該当ページも置いておく(本人がアプリの「解答を見る」で自分で丸つけする。
提出されたときは grade_job.py が答えと照らす)。

本のページ画像と、問題番号→ページの対応表は ~/printnote-ai/books/connect/ にある
(MacでPDFを文字に起こして作ったもの。rNNN.jpg と index.json)。

agenda_job.py の予定づくりから呼ばれる。単体でも動かせる:
  python3 connect_job.py [--dry-run] [カレンダーの行 ...]
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
import sys
import time
import urllib.request
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PB, PocketBase, record_id  # noqa: E402

BOOK_DIR = os.path.expanduser("~/printnote-ai/books/connect")
PER_SESSION = 8  # 1回に解く問題の数のめやす
MAX_SESSIONS = 4
SUBJECT = {"II": "数学Ⅱ", "B": "数学B"}

MATH_WORDS = re.compile(r"コネクト|Connect|CONNECT|数Ⅱ|数学Ⅱ|数学II|総数|総合数学|数B|数学B")
QUIZ_WORDS = re.compile(r"小テスト|📝")
RANGE = re.compile(r"(\d{1,3})\s*[-–―〜~～]\s*(\d{1,3})")
EXCLUDE = re.compile(r"(\d{1,3}(?:\s*[、,・]\s*\d{1,3})*)\s*を除く")


def load_index() -> dict:
    with open(os.path.join(BOOK_DIR, "index.json"), encoding="utf-8") as f:
        raw = json.load(f)
    return {name: {int(k): v for k, v in raw[name].items()} for name in ("II", "B", "ansII", "ansB")}


def quizzes(calendar: str | None, today: dt.date) -> list[dict]:
    """カレンダーの行から、これからのコネクトの小テストを読む。"""
    out = []
    for line in (calendar or "").splitlines():
        m = re.match(r"^\s*[-・]?\s*(\d{4}-\d{2}-\d{2})\b", line)
        if not m or not QUIZ_WORDS.search(line) or not MATH_WORDS.search(line):
            continue
        if re.search(r"ターゲット|Vintage|構文|古文|漢文|現代文", line):
            continue
        date = dt.date.fromisoformat(m.group(1))
        if date <= today:
            continue
        text = line[m.end():]
        ranges = [(int(a), int(b)) for a, b in RANGE.findall(text) if int(a) < int(b) <= int(a) + 80]
        if not ranges:
            continue
        excluded = {int(n) for grp in EXCLUDE.findall(text) for n in re.findall(r"\d{1,3}", grp)}
        part = "B" if re.search(r"総数|総合数学|数B|数学B|数列", text) else "II"
        nums = sorted({n for a, b in ranges for n in range(a, b + 1)} - excluded)
        if nums:
            out.append({"date": date, "part": part, "numbers": nums, "excluded": sorted(excluded),
                        "label": f"{ranges[0][0]}-{ranges[-1][1]}", "line": line.strip()})
    return out


def nearest(index: dict[int, int], n: int, upper: bool = False) -> int | None:
    """番号 n の載ったページ(対応表に無ければ、近い番号のページ)。"""
    if n in index:
        return index[n]
    keys = sorted(index)
    if upper:
        bigger = [k for k in keys if k > n]
        return index[bigger[0]] if bigger else (index[keys[-1]] if keys else None)
    smaller = [k for k in keys if k < n]
    return index[smaller[-1]] if smaller else (index[keys[0]] if keys else None)


def problem_rows(ix: dict, part: str, nums: list[int]) -> list[int]:
    probs = ix[part]
    first = nearest(probs, nums[0])
    last = nearest(probs, nums[-1])
    after = nearest(probs, nums[-1] + 1, upper=True)
    if first is None or last is None:
        return []
    end = last
    # 最後の問題が次のページへ続くことがあるので、次の問題が別のページなら1枚足す。
    if after is not None and after > last:
        end = last + 1
    return list(range(first, max(first, end) + 1))


def answer_rows(ix: dict, part: str, nums: list[int]) -> list[int]:
    ans = ix["ans" + part]
    a = nearest(ans, nums[0])
    b = nearest(ans, nums[-1], upper=True)
    if a is None or b is None:
        return []
    return list(range(min(a, b), max(a, b) + 1))


def jpeg_size(data: bytes) -> tuple[int, int]:
    i = 2
    while i < len(data):
        if data[i] != 0xFF:
            i += 1
            continue
        marker = data[i + 1]
        length = int.from_bytes(data[i + 2:i + 4], "big")
        if marker in (0xC0, 0xC1, 0xC2):
            h = int.from_bytes(data[i + 5:i + 7], "big")
            w = int.from_bytes(data[i + 7:i + 9], "big")
            return w, h
        i += 2 + length
    raise ValueError("JPEGの大きさが読めません")


def pdf_from_jpegs(images: list[bytes]) -> bytes:
    """JPEGを1枚1ページにしたPDF(外部の道具なし)。"""
    objs: list[bytes] = []
    pages = []
    for data in images:
        w, h = jpeg_size(data)
        if w > h:
            pw, ph = 842.0, 842.0 * h / w
        else:
            pw, ph = 842.0 * w / h, 842.0
        img = len(objs) + 1
        objs.append(b"<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB "
                    b"/BitsPerComponent 8 /Filter /DCTDecode /Length %d >>\nstream\n" % (w, h, len(data))
                    + data + b"\nendstream")
        content = b"q %.2f 0 0 %.2f 0 0 cm /Im0 Do Q" % (pw, ph)
        objs.append(b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream")
        pages.append((img, img + 1, pw, ph))
    n_pages_obj = len(objs) + 1 + len(pages)
    page_ids = []
    for img, cont, pw, ph in pages:
        page_ids.append(len(objs) + 1)
        objs.append(b"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %.2f %.2f] "
                    b"/Resources << /XObject << /Im0 %d 0 R >> >> /Contents %d 0 R >>"
                    % (n_pages_obj, pw, ph, img, cont))
    objs.append(b"<< /Type /Pages /Kids [%s] /Count %d >>"
                % (b" ".join(b"%d 0 R" % p for p in page_ids), len(page_ids)))
    objs.append(b"<< /Type /Catalog /Pages %d 0 R >>" % n_pages_obj)
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for k, body in enumerate(objs, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % k + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for off in offsets:
        out += b"%010d 00000 n \n" % off
    out += b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, len(objs), xref)
    return bytes(out)


def put_blob(pb: PocketBase, key: str, data: bytes, filename: str, mime: str) -> None:
    """blobs に置く(契約は ~/SERVER.md 3.1)。同じ key がもうあれば置かない。"""
    rid = record_id("b:" + key)
    if pb.get("blobs", rid):
        return
    boundary = uuid.uuid4().hex
    parts = []
    for name, value in (("id", rid), ("key", key)):
        parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode())
    parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{filename}"\r\n'
                 f"Content-Type: {mime}\r\n\r\n".encode() + data + b"\r\n")
    body = b"".join(parts) + f"--{boundary}--\r\n".encode()
    req = urllib.request.Request(f"{PB}/api/collections/blobs/records", data=body, method="POST")
    req.add_header("X-Printnote-Key", pb.key)
    req.add_header("Content-Type", f"multipart/form-data; boundary={boundary}")
    with urllib.request.urlopen(req, timeout=120) as r:
        r.read()


def read_rows(rows: list[int]) -> list[bytes]:
    out = []
    for r in rows:
        with open(os.path.join(BOOK_DIR, f"r{r:03d}.jpg"), "rb") as f:
            out.append(f.read())
    return out


def numbers_label(nums: list[int], excluded: list[int]) -> str:
    skip = [n for n in excluded if nums[0] < n < nums[-1]]
    return f"{nums[0]}〜{nums[-1]}" + (f"（{'・'.join(map(str, skip))}を除く）" if skip else "")


def sync(pb: PocketBase, calendar: str | None, today: dt.date, dry_run: bool = False) -> list[str]:
    """これからのコネクトの小テストについて、まだ無ければ問題ノートを作る。作ったIDを返す。"""
    if not os.path.exists(os.path.join(BOOK_DIR, "index.json")):
        return []
    ix = load_index()
    made = []
    for q in quizzes(calendar, today):
        base = f"connect_{q['date'].isoformat()}_{q['part']}_{q['label']}"
        if not dry_run:
            same = [r for r in pb.list(
                "assignments", f'assignment_id ~ "_{q["part"]}_{q["label"]}_" && deleted != true',
                per_page=20) if str(r.get("assignment_id", "")).startswith("connect_")]
            if same:
                # 同じ範囲の問題ノートがもうある。テストの日が動いていたら、本番の日だけ直す。
                for r in same:
                    if r.get("due") != q["date"].isoformat():
                        pb.upsert("assignments", r["id"], {
                            "due": q["date"].isoformat(),
                            "title": re.sub(r"（\d+/\d+の小テスト）",
                                            f"（{q['date'].month}/{q['date'].day}の小テスト）",
                                            r.get("title") or ""),
                            "device": "server", "edited": int(time.time() * 1000)})
                        print(f"{r['assignment_id']}: due -> {q['date']}")
                continue
        nums = q["numbers"]
        days = (q["date"] - today).days
        sessions = max(1, min(MAX_SESSIONS, days, math.ceil(len(nums) / PER_SESSION)))
        size = math.ceil(len(nums) / sessions)
        chunks = [nums[i:i + size] for i in range(0, len(nums), size)]
        subject = SUBJECT[q["part"]]
        for k, chunk in enumerate(chunks):
            # テストまで日があれば、前日までの直近の数日に1回ずつ。足りなければ今日から詰める。
            for_date = max(today, q["date"] - dt.timedelta(days=len(chunks) - k))
            aid = f"{base}_{k + 1}of{len(chunks)}"
            label = numbers_label(chunk, q["excluded"])
            title = f"{subject} コネクト {label}（{q['date'].month}/{q['date'].day}の小テスト）"
            p_rows, a_rows = problem_rows(ix, q["part"], chunk), answer_rows(ix, q["part"], chunk)
            print(f"{aid}: {for_date} p{p_rows} a{a_rows}")
            if dry_run or not p_rows:
                continue
            problem_key = f"assignments/{aid}/problems.pdf"
            answer_key = f"assignments/{aid}/answers.pdf"
            put_blob(pb, problem_key, pdf_from_jpegs(read_rows(p_rows)), "problems.pdf", "application/pdf")
            answer_images = []
            if a_rows:
                put_blob(pb, answer_key, pdf_from_jpegs(read_rows(a_rows)), "answers.pdf", "application/pdf")
                for r in a_rows:
                    key = f"books/connect/r{r:03d}.jpg"
                    put_blob(pb, key, read_rows([r])[0], f"r{r:03d}.jpg", "image/jpeg")
                    answer_images.append(key)
            excluded = [n for n in q["excluded"] if chunk[0] < n < chunk[-1]]
            pb.upsert("assignments", record_id("a:" + aid), {
                "assignment_id": aid, "kind": "quiz_prep", "subject": subject, "title": title,
                "for_date": for_date.isoformat(), "due": q["date"].isoformat(),
                "source": {"ranges": [f"コネクト{subject} {label}"], "books": ["コネクト 数学Ⅱ＋B"],
                           "calendar": q["line"][:200]},
                "status": "new", "problem_key": problem_key,
                "answer_key": answer_key if a_rows else "",
                "content": {
                    # 本人の希望(2026-10-15): 採点は自分でする。アプリは「提出」の代わりに「解答を見る」を出す。
                    "self_grade": True,
                    "problems_markdown": (
                        f"コネクト{subject}の問題 {', '.join(map(str, chunk))} を解く"
                        + (f"（{'・'.join(map(str, excluded))} は除く）" if excluded else "")
                        + "。ページにはほかの番号の問題も写っているが、採点するのはこの番号だけ。"
                        + "小問(1)(2)…はそれぞれ1問として数える。"),
                    "answer_images": answer_images,
                    "answer_note": "添付の最後の画像は本の「答と略解」のページ。対象の番号の答えを探して使う。"
                                   "略解しか無い・読めないときは、自分で解いて確かめる。",
                },
                "deleted": False, "device": "server", "edited": int(time.time() * 1000),
            })
            made.append(aid)
    return made


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--dry-run"]
    dry = "--dry-run" in sys.argv
    today = dt.datetime.now(JST).date()
    if args:
        calendar = "\n".join(args)
    else:
        import agenda_job
        calendar = agenda_job.calendar_for(today)
    made = sync(PocketBase(), calendar, today, dry_run=dry)
    print(f"made {len(made)}: {made}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
