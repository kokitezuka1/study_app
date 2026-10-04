#!/usr/bin/env python3
"""英単語ターゲット1900の単語一覧に例文を加えたPDFを作る。

使い方: target_pdf.py <words.json> <examples.json> <出力PDF>
words.json は単語一覧のPDFから取り出した [{no, word, meaning}]、examples.json は
サーバーの target_examples.py が作った {番号: {example, ja}}。
HTMLの表にして、Mac の WebKit で印刷して PDF にする(tools/html_to_pdf.swift)。
"""

from __future__ import annotations

import html
import json
import os
import subprocess
import sys
import tempfile
import time

BROWSERS = [
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
]

CSS = """
@page { size: A4; margin: 14mm 12mm 14mm 12mm; }
* { box-sizing: border-box; }
body { font-family: "Hiragino Sans", "Hiragino Kaku Gothic ProN", -apple-system, sans-serif;
       color: #2F3E46; font-size: 9.2pt; line-height: 1.45; margin: 0; }
h1 { font-size: 17pt; letter-spacing: -0.02em; margin: 0 0 2mm; }
.sub { color: #6B7B82; font-size: 8.5pt; margin-bottom: 5mm; }
table { width: 100%; border-collapse: collapse; table-layout: fixed; }
thead th { text-align: left; font-size: 7.8pt; color: #6B7B82; font-weight: 600;
           border-bottom: 1.2px solid #5E8B7E; padding: 1.5mm 1.5mm; }
td { border-bottom: 0.5px solid #D5DEDF; padding: 1.6mm 1.5mm; vertical-align: top; }
tr { break-inside: avoid; }
.no { width: 9%; color: #6B7B82; font-variant-numeric: tabular-nums; }
.word { width: 17%; font-weight: 700; font-size: 10pt; }
.meaning { width: 27%; }
.example { width: 47%; }
.en { font-family: "Helvetica Neue", "Hiragino Sans", sans-serif; }
.ja { color: #6B7B82; font-size: 8.4pt; }
.part { font-size: 10pt; font-weight: 700; color: #5E8B7E; padding-top: 4mm;
        border-bottom: none; }
"""


def build_html(words: list[dict], examples: dict) -> str:
    rows = []
    for w in words:
        if (w["no"] - 1) % 100 == 0:
            end = min(w["no"] + 99, words[-1]["no"])
            rows.append(f'<tr><td class="part" colspan="4">No.{w["no"]}–{end}</td></tr>')
        ex = examples.get(str(w["no"])) or {}
        example = ""
        if ex:
            example = (f'<div class="en">{html.escape(ex.get("example", ""))}</div>'
                       f'<div class="ja">{html.escape(ex.get("ja", ""))}</div>')
        rows.append(
            f'<tr><td class="no">{w["no"]}</td>'
            f'<td class="word en">{html.escape(w["word"])}</td>'
            f'<td class="meaning">{html.escape(w["meaning"])}</td>'
            f'<td class="example">{example}</td></tr>')
    return f"""<!doctype html><html lang="ja"><head><meta charset="utf-8">
<title>英単語ターゲット1900 例文つき</title><style>{CSS}</style></head><body>
<h1>英単語ターゲット1900 例文つき</h1>
<div class="sub">単語一覧(6訂版)に、学習用のオリジナル例文と和訳を加えたもの。</div>
<table><thead><tr><th class="no">No.</th><th class="word">単語</th><th class="meaning">意味</th>
<th class="example">例文・訳</th></tr></thead><tbody>
{''.join(rows)}
</tbody></table></body></html>"""


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__)
        return 1
    words = json.load(open(sys.argv[1], encoding="utf-8"))
    examples = json.load(open(sys.argv[2], encoding="utf-8"))
    out = os.path.abspath(sys.argv[3])
    with tempfile.TemporaryDirectory() as tmp:
        page = os.path.join(tmp, "target.html")
        with open(page, "w", encoding="utf-8") as f:
            f.write(build_html(words, examples))
        # Mac の WebKit で印刷する(tools/html_to_pdf.swift)。
        swift = os.path.join(os.path.dirname(os.path.abspath(__file__)), "html_to_pdf.swift")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        subprocess.run(["swift", swift, page, out], check=True, timeout=300)
    print(f"wrote {out} ({sum(1 for w in words if str(w['no']) in examples)}/{len(words)} 例文)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
