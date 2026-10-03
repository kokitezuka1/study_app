#!/usr/bin/env python3
"""pdf_ocr の結果(1ページ1行のJSON)を、印刷のページ番号つきの .ocr.md に分けて書く。

見開きのスキャンでは、PDFの1ページに本の2ページ(左・右)が入る。印刷のページ番号は
「PDFのページ×2 + 左右 + ずれ」で決まるので、読み取れたページ番号から、近くのページで
多く一致する「ずれ」を求めて、読み取れなかったページにも番号を付ける。

使い方: assemble_ocr.py <ocr.jsonl> <出力フォルダ> <教材名> [1ファイルのページ数(10)]
出力: 「<教材名> p.250-259.ocr.md」(10ページずつ)と「<教材名> 索引.md」
"""

from __future__ import annotations

import json
import os
import re
import sys
from collections import Counter


def main() -> int:
    if len(sys.argv) < 4:
        print(__doc__)
        return 1
    src, out_dir, name = sys.argv[1], sys.argv[2], sys.argv[3]
    per_file = int(sys.argv[4]) if len(sys.argv) > 4 else 10
    rows = [json.loads(line) for line in open(src, encoding="utf-8") if line.strip()]

    # 左右のページを、0,1,2…と通しで並べたときの位置。
    for r in rows:
        r["slot"] = (r["pdf"] - 1) * 2 + (1 if r["side"] == "R" else 0)

    # 読み取れたページ番号から「ずれ」を求める(近くのページの多数決)。
    def offset_near(i: int) -> int | None:
        votes = Counter()
        for r in rows[max(0, i - 24): i + 25]:
            n = r.get("number")
            if isinstance(n, int):
                votes[n - r["slot"]] += 1
        if not votes:
            return None
        best, count = votes.most_common(1)[0]
        return best if count >= 3 else None

    for i, r in enumerate(rows):
        off = offset_near(i)
        r["page"] = r["slot"] + off if off is not None else None

    numbered = [r for r in rows if r["page"] is not None and r["page"] > 0]
    os.makedirs(out_dir, exist_ok=True)
    section_re = re.compile(r"(第\s*\d+\s*章[・･ ]?[^\n]{0,20}|Section\s*\d{3})")

    index_lines = [f"# {name} 索引", "",
                   "> スキャンを文字に起こしたもの(自動)。範囲ごとのファイルは学習マネージャーが問題ノートの材料に使う。", ""]
    if not numbered:
        print("ページ番号を決められませんでした")
        return 1
    first = min(r["page"] for r in numbered)
    last = max(r["page"] for r in numbered)
    start = (first // per_file) * per_file
    files = 0
    while start <= last:
        end = start + per_file - 1
        pages = sorted((r for r in numbered if start <= r["page"] <= end), key=lambda r: r["page"])
        start += per_file
        if not pages:
            continue
        lo, hi = pages[0]["page"], pages[-1]["page"]
        sections: list[str] = []
        for r in pages:
            for m in section_re.findall(r["text"]):
                label = re.sub(r"\s+", " ", m).strip()
                if label not in sections:
                    sections.append(label)
        head = "、".join(sections[:8])
        title = f"{name} p.{lo:03d}-{hi:03d}"
        body = [f"# {title}", ""]
        if head:
            body += [f"含まれる章・Section: {head}", ""]
        for r in pages:
            body += [f"## p.{r['page']}", "", r["text"].strip(), ""]
        path = os.path.join(out_dir, f"{title}.ocr.md")
        with open(path, "w", encoding="utf-8") as f:
            f.write("\n".join(body).rstrip() + "\n")
        index_lines.append(f"- [[{title}.ocr]]" + (f" — {head}" if head else ""))
        files += 1
    with open(os.path.join(out_dir, f"{name} 索引.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(index_lines) + "\n")
    missing = len(rows) - len(numbered)
    print(f"{files} files, pages {first}-{last}, unnumbered {missing}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
