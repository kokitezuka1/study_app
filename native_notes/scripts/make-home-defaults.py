#!/usr/bin/env python3
"""Swift 版ノートの「組み込みの値」（HomeServerDefaults.plist）を作る。

今のアプリ（study_app）の、git に入れていない lib/data/home_server_secrets.dart にある定数
（homeServerDefaultUrl・homeServerUrls・homeServerDefaultAiToken・homeServerSyncKey・
homeServerRootCertificate）を読み、git に入れない
native_notes/NotesApp/Resources/HomeServerDefaults.plist に書く。

- 書くのはその1か所だけ（git で無視されていることを確かめてから書く）。
- 値は画面に出さない（「あり／なし」と件数だけ）。
- Dart のファイルが無ければ、理由を言って止まる（何も書かない）。

使い方（リポジトリのどこからでも）:
    python3 native_notes/scripts/make-home-defaults.py
そのあと native_notes で `xcodegen generate` をしてから組み立てる。

--source で読む Dart のファイルを変えられる（試すとき用）。--dry-run は読むだけで書かない。
"""

from __future__ import annotations

import argparse
import os
import plistlib
import re
import subprocess
import sys
import tempfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
NATIVE_DIR = os.path.dirname(SCRIPT_DIR)
REPO_DIR = os.path.dirname(NATIVE_DIR)
DEFAULT_SOURCE = os.path.join(REPO_DIR, "study_app", "lib", "data", "home_server_secrets.dart")
OUTPUT = os.path.join(NATIVE_DIR, "NotesApp", "Resources", "HomeServerDefaults.plist")

# Dart の定数の名前 → plist のキー。
STRING_KEYS = {
    "homeServerDefaultUrl": "baseURL",
    "homeServerDefaultAiToken": "aiToken",
    "homeServerSyncKey": "syncKey",
    "homeServerRootCertificate": "rootCertificatePEM",
}
LIST_KEYS = {
    "homeServerUrls": "alternateURLs",
}


class ParseError(Exception):
    """読めなかった（メッセージに値は入れない。行の番号と定数の名前だけ）。"""


class DartReader:
    """Dart の const の文字列・文字列のリストだけを読む小さな読み手。"""

    def __init__(self, text: str):
        self.text = text
        self.pos = 0

    def line(self) -> int:
        return self.text.count("\n", 0, self.pos) + 1

    def fail(self, what: str) -> ParseError:
        return ParseError(f"{self.line()} 行目: {what}")

    def skip_space(self) -> None:
        t = self.text
        while self.pos < len(t):
            if t[self.pos].isspace():
                self.pos += 1
            elif t.startswith("//", self.pos):
                end = t.find("\n", self.pos)
                self.pos = len(t) if end < 0 else end + 1
            elif t.startswith("/*", self.pos):
                end = t.find("*/", self.pos + 2)
                if end < 0:
                    raise self.fail("閉じていないコメントがあります")
                self.pos = end + 2
            else:
                break

    def peek_string_start(self) -> bool:
        t = self.text
        p = self.pos
        if p < len(t) and t[p] == "r":
            p += 1
        return p < len(t) and t[p] in "'\""

    def read_string_literal(self) -> str:
        t = self.text
        raw = False
        if t[self.pos] == "r":
            raw = True
            self.pos += 1
        quote = t[self.pos]
        triple = t.startswith(quote * 3, self.pos)
        delim = quote * 3 if triple else quote
        self.pos += len(delim)
        if triple:
            # 開きの ''' のあと、空白だけの行が続くときは、その行（改行まで）を捨てる（Dart と同じ）。
            m = re.match(r"[ \t]*\r?\n", t[self.pos:])
            if m:
                self.pos += m.end()
        out = []
        while True:
            if self.pos >= len(t):
                raise self.fail("閉じていない文字列があります")
            if t.startswith(delim, self.pos):
                self.pos += len(delim)
                return "".join(out)
            ch = t[self.pos]
            if not triple and ch == "\n":
                raise self.fail("文字列の途中で改行しています")
            if raw:
                out.append(ch)
                self.pos += 1
                continue
            if ch == "$":
                raise self.fail("文字列の中の $（埋め込み）は読めません。\\$ にするか r'…' にしてください")
            if ch == "\\":
                self.pos += 1
                if self.pos >= len(t):
                    raise self.fail("文字列の最後が \\ です")
                e = t[self.pos]
                simple = {"n": "\n", "t": "\t", "r": "\r", "b": "\b", "f": "\f", "v": "\v"}
                if e in simple:
                    out.append(simple[e])
                    self.pos += 1
                elif e == "x":
                    hexits = t[self.pos + 1:self.pos + 3]
                    if not re.fullmatch(r"[0-9A-Fa-f]{2}", hexits):
                        raise self.fail("\\x のあとが16進の2桁ではありません")
                    out.append(chr(int(hexits, 16)))
                    self.pos += 3
                elif e == "u":
                    if t.startswith("{", self.pos + 1):
                        end = t.find("}", self.pos + 2)
                        hexits = t[self.pos + 2:end] if end > 0 else ""
                        if not re.fullmatch(r"[0-9A-Fa-f]{1,6}", hexits):
                            raise self.fail("\\u{…} が正しくありません")
                        out.append(chr(int(hexits, 16)))
                        self.pos = end + 1
                    else:
                        hexits = t[self.pos + 1:self.pos + 5]
                        if not re.fullmatch(r"[0-9A-Fa-f]{4}", hexits):
                            raise self.fail("\\u のあとが16進の4桁ではありません")
                        out.append(chr(int(hexits, 16)))
                        self.pos += 5
                elif e == "\n":
                    raise self.fail("文字列の中の \\ と改行は読めません")
                else:
                    out.append(e)  # \' \" \\ \$ など
                    self.pos += 1
                continue
            out.append(ch)
            self.pos += 1

    def read_string_expression(self) -> str:
        """となりに並べた文字列（'a' 'b'）はつなげる。"""
        parts = []
        self.skip_space()
        if not self.peek_string_start():
            raise self.fail("文字列ではない値があります（'…' か r'''…''' にしてください）")
        while True:
            parts.append(self.read_string_literal())
            self.skip_space()
            if not self.peek_string_start():
                return "".join(parts)

    def read_list(self) -> list[str]:
        t = self.text
        self.skip_space()
        if t.startswith("const", self.pos) and not (t[self.pos + 5:self.pos + 6].isalnum()):
            self.pos += 5
            self.skip_space()
        if t.startswith("<", self.pos):
            end = t.find(">", self.pos)
            if end < 0:
                raise self.fail("<String> が閉じていません")
            self.pos = end + 1
            self.skip_space()
        if not t.startswith("[", self.pos):
            raise self.fail("リスト（[…]）ではありません")
        self.pos += 1
        items = []
        while True:
            self.skip_space()
            if t.startswith("]", self.pos):
                self.pos += 1
                return items
            items.append(self.read_string_expression())
            self.skip_space()
            if t.startswith(",", self.pos):
                self.pos += 1
            elif not t.startswith("]", self.pos):
                raise self.fail("リストの区切り（, か ]）がありません")

    def expect_semicolon(self) -> None:
        self.skip_space()
        if not self.text.startswith(";", self.pos):
            raise self.fail("; がありません")
        self.pos += 1


def find_constant(text: str, name: str) -> int | None:
    """`const [型] name =` の = のあとの位置（無ければ None）。"""
    pattern = re.compile(
        r"(?m)^[ \t]*(?:const|final)\s+(?:[A-Za-z_<>?, ]+\s+)?" + re.escape(name) + r"\s*="
    )
    m = pattern.search(text)
    return m.end() if m else None


def parse_secrets(text: str) -> tuple[dict, list[str]]:
    """Dart の中身から plist の辞書を作る。見つからなかった定数の名前も返す。"""
    result: dict = {"baseURL": "", "alternateURLs": [], "aiToken": "", "syncKey": "", "rootCertificatePEM": ""}
    missing: list[str] = []
    for name, key in STRING_KEYS.items():
        start = find_constant(text, name)
        if start is None:
            missing.append(name)
            continue
        reader = DartReader(text)
        reader.pos = start
        try:
            value = reader.read_string_expression()
            reader.expect_semicolon()
        except ParseError as error:
            raise ParseError(f"{name} を読めません（{error}）") from None
        result[key] = value.strip()
    for name, key in LIST_KEYS.items():
        start = find_constant(text, name)
        if start is None:
            missing.append(name)
            continue
        reader = DartReader(text)
        reader.pos = start
        try:
            values = reader.read_list()
            reader.expect_semicolon()
        except ParseError as error:
            raise ParseError(f"{name} を読めません（{error}）") from None
        result[key] = [v.strip() for v in values if v.strip()]
    return result, missing


def describe(values: dict) -> list[str]:
    """値を出さずに、何が入っているかだけを言う。"""
    def has(key: str) -> str:
        return "あり" if values[key] else "なし（空）"

    pem = values["rootCertificatePEM"]
    lines = [
        f"  baseURL（いつものアドレス）     : {has('baseURL')}",
        f"  alternateURLs（ほかのアドレス）: {len(values['alternateURLs'])} 件",
        f"  aiToken（AI の合言葉）         : {has('aiToken')}",
        f"  syncKey（同期の合言葉）        : {has('syncKey')}",
        f"  rootCertificatePEM（証明書）   : {has('rootCertificatePEM')}",
    ]
    if pem and "-----BEGIN CERTIFICATE-----" not in pem:
        lines.append("  注意: 証明書に -----BEGIN CERTIFICATE----- が見つかりません（PEM ではないかもしれません）")
    for url in [values["baseURL"]] + values["alternateURLs"]:
        if url and not re.match(r"(?i)^https?://", url):
            lines.append("  注意: https:// で始まらないアドレスがあります")
            break
    return lines


def output_is_ignored() -> bool | None:
    """書き先が git で無視されているか（git が使えなければ None）。"""
    try:
        r = subprocess.run(
            ["git", "-C", NATIVE_DIR, "check-ignore", "-q", OUTPUT],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
    except OSError:
        return None
    if r.returncode == 0:
        return True
    if r.returncode == 1:
        return False
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description="HomeServerDefaults.plist（組み込みの値）を作る")
    parser.add_argument("--source", default=DEFAULT_SOURCE,
                        help="読む Dart のファイル（既定: study_app/lib/data/home_server_secrets.dart）")
    parser.add_argument("--dry-run", action="store_true", help="読むだけで書かない")
    args = parser.parse_args()

    source = os.path.abspath(args.source)
    if not os.path.isfile(source):
        print(f"エラー: {source} がありません。", file=sys.stderr)
        print("  今のアプリの home_server_secrets.dart（git に入れていないファイル）がこの Mac にあるか確かめてください。",
              file=sys.stderr)
        print("  ひな形は study_app/lib/data/home_server_secrets.example.dart です。何も書いていません。", file=sys.stderr)
        return 1
    try:
        with open(source, encoding="utf-8") as f:
            text = f.read()
    except (OSError, UnicodeDecodeError) as error:
        print(f"エラー: {source} を読めません（{type(error).__name__}）。何も書いていません。", file=sys.stderr)
        return 1

    try:
        values, missing = parse_secrets(text)
    except ParseError as error:
        print(f"エラー: {error}。何も書いていません。", file=sys.stderr)
        return 1

    print(f"読んだファイル: {source}")
    for name in missing:
        print(f"  注意: {name} が見つかりません（空にします）")
    for line in describe(values):
        print(line)

    if args.dry_run:
        print("--dry-run なので書いていません。")
        return 0

    ignored = output_is_ignored()
    if ignored is False:
        print(f"エラー: {OUTPUT} が git で無視されていません（.gitignore を確かめてください）。何も書いていません。",
              file=sys.stderr)
        return 1
    if ignored is None:
        print("  注意: git で無視されているか確かめられませんでした（git が無い？）。.gitignore にある前提で書きます。")

    os.makedirs(os.path.dirname(OUTPUT), exist_ok=True)
    # 途中で止まっても半端なファイルが残らないよう、隣に書いてから置き換える。
    fd, temp = tempfile.mkstemp(prefix=".HomeServerDefaults.", suffix=".plist", dir=os.path.dirname(OUTPUT))
    try:
        with os.fdopen(fd, "wb") as f:
            plistlib.dump(values, f, fmt=plistlib.FMT_XML, sort_keys=False)
        os.chmod(temp, 0o600)
        os.replace(temp, OUTPUT)
    except BaseException:
        if os.path.exists(temp):
            os.remove(temp)
        raise
    print(f"書きました: {OUTPUT}")
    print("次に native_notes で `xcodegen generate` をしてから組み立ててください（ファイルをアプリに入れるため）。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
