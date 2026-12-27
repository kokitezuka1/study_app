#!/usr/bin/env python3
"""ノートアプリの命令 page_image の絵を、MCP の画像として返すための部品。

アプリは絵を PocketBase の blobs に置き、結果(kv `secretary:appres:<命令id>`)の data.image.blob に
キーだけを書く。ここは、そのキーの絵を取り出して {"type": "image", ...} にし、読めたら blobs の行を消す。

使い方(app_do と app_result が返事を作る所で):

    content = [{"type": "text", "text": text}]          # 今までどおりの文字
    image = page_image.take(PB, key, command_id)         # 無ければ None
    if image:
        content.append(image)
    return {"content": content}

PB は PocketBase の場所、key は X-Printnote-Key の合言葉(どちらも今 app_do が使っているもの)。
ノートのデータ(notes・pages)は読まない・書かない。消すのは `duet-page/` で始まる blobs だけ。
"""

from __future__ import annotations

import base64
import datetime as dt
import hashlib
import json
import urllib.error
import urllib.parse
import urllib.request

PREFIX = "duet-page/"
MAX_BYTES = 3 * 1024 * 1024
STALE_MINUTES = 10


def record_id(name: str) -> str:
    return hashlib.sha1(name.encode()).hexdigest()[:15]


def _call(base: str, key: str, method: str, path: str, limit: int | None = None) -> tuple[int, bytes]:
    req = urllib.request.Request(base.rstrip("/") + path, method=method)
    req.add_header("X-Printnote-Key", key)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, r.read() if limit is None else r.read(limit + 1)
    except urllib.error.HTTPError as e:
        return e.code, b""


def _json(base: str, key: str, path: str) -> dict:
    code, body = _call(base, key, "GET", path)
    if code != 200:
        return {}
    try:
        value = json.loads(body)
    except ValueError:
        return {}
    return value if isinstance(value, dict) else {}


def _delete(base: str, key: str, rid: str) -> None:
    _call(base, key, "DELETE", f"/api/collections/blobs/records/{rid}")


def take(base: str, key: str, command_id: str) -> dict | None:
    """命令の結果に絵があれば、MCP の画像にして返し、サーバーからは消す。

    絵の無い命令・もう消えた絵・つながらない時は None(文字の返事はそのまま返せる)。"""
    try:
        row = _json(base, key, f"/api/collections/kv/records/{record_id('k:secretary:appres:' + command_id)}")
        result = row.get("data") if isinstance(row.get("data"), dict) else {}
        data = result.get("data") if isinstance(result.get("data"), dict) else {}
        info = data.get("image") if isinstance(data.get("image"), dict) else {}
        blob = str(info.get("blob") or "")
        if result.get("state") != "done" or not blob.startswith(PREFIX):
            return None
        rid = record_id("b:" + blob)
        record = _json(base, key, f"/api/collections/blobs/records/{rid}")
        name = str(record.get("file") or "")
        if not name:
            return None
        code, body = _call(base, key, "GET", f"/api/files/blobs/{rid}/{urllib.parse.quote(name, safe='')}", MAX_BYTES)
        if code != 200:
            return None
        _delete(base, key, rid)
        if len(body) > MAX_BYTES or not body.startswith(b"\xff\xd8"):
            return None
        return {"type": "image", "data": base64.b64encode(body).decode(), "mimeType": "image/jpeg"}
    except OSError:
        return None
    finally:
        try:
            sweep(base, key)
        except OSError:
            pass


def sweep(base: str, key: str, now: dt.datetime | None = None) -> int:
    """取りに来なかった絵を消す(STALE_MINUTES 分より古いもの)。行に時刻が無ければ何もしない。"""
    now = now or dt.datetime.now(dt.timezone.utc)
    query = urllib.parse.urlencode({"perPage": "50", "skipTotal": "1", "filter": f'key ~ "{PREFIX}"'})
    count = 0
    for row in _json(base, key, f"/api/collections/blobs/records?{query}").get("items") or []:
        if not str(row.get("key") or "").startswith(PREFIX):
            continue
        stamp = str(row.get("created") or row.get("updated") or "").replace(" ", "T").replace("Z", "+00:00")
        try:
            made = dt.datetime.fromisoformat(stamp)
        except ValueError:
            continue
        if made.tzinfo is None:
            made = made.replace(tzinfo=dt.timezone.utc)
        if now - made > dt.timedelta(minutes=STALE_MINUTES):
            _delete(base, key, str(row.get("id")))
            count += 1
    return count
