#!/usr/bin/env python3
"""ノートの上の解説を話す声(Google Cloud Text-to-Speech の Chirp 3: HD)を作る部品。

bridge.py の `POST /tts`(アプリからは `/ai/tts`)が、ほかの道と同じ合言葉を確かめたあとで呼ぶ:

    status, content_type, body = tts_voice.handle(送られてきた JSON の辞書)

決まり:
- キーは KEY_FILE にだけ置く(本人が `python3 tts_voice.py set-key` で入れる)。返事・記録・エラーの文には出さない。
- お金がかからないように、送る前に文字数を数え、月の上限で止める。無料は月100万文字。Google の数え方が
  文字でもバイトでも超えないように、50万文字か90万バイトの早い方で止める(日本語はおよそ30万文字)。
  数えた記録が読めない時は、0 とみなさずに止める。
- 同じ文・同じ声は、前に作った音を使う(数えない)。
"""

from __future__ import annotations

import base64
import contextlib
import datetime as dt
import fcntl
import getpass
import hashlib
import json
import os
import pathlib
import sys
import tempfile
import threading
import urllib.error
import urllib.request
import zoneinfo

URL = "https://texttospeech.googleapis.com/v1/text:synthesize"
KEY_FILE = pathlib.Path("~/.config/printnote-tts.key").expanduser()
DATA_DIR = pathlib.Path("~/printnote-ai/tts").expanduser()

CHAR_LIMIT = 500_000
BYTE_LIMIT = 900_000
MAX_CHARS = 1_000
CACHE_BYTES = 400 * 1024 * 1024
TIMEOUT = 20

DEFAULT_VOICE = "Kore"
VOICES = frozenset(
    "Achernar Achird Algenib Algieba Alnilam Aoede Autonoe Callirrhoe Charon Despina Enceladus Erinome Fenrir "
    "Gacrux Iapetus Kore Laomedeia Leda Orus Puck Pulcherrima Rasalgethi Sadachbia Sadaltager Schedar Sulafat "
    "Umbriel Vindemiatrix Zephyr Zubenelgenubi".split()
)
SAMPLES = ("Kore", "Aoede", "Charon", "Puck")
SAMPLE_TEXT = "ナッジとは、a little change、小さな変化のことです。上のピアノの階段が、その例ですね。"

_lock = threading.Lock()


class VoiceError(Exception):
    """アプリに返す失敗。message に、キーや Google の生の文は入れない。"""

    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


# ---- 数える


def month(now: dt.datetime | None = None) -> str:
    """Google の請求と同じ、太平洋時間の月。"""
    now = now or dt.datetime.now(dt.timezone.utc)
    return now.astimezone(zoneinfo.ZoneInfo("America/Los_Angeles")).strftime("%Y-%m")


def _write(path: pathlib.Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, name = tempfile.mkstemp(dir=path.parent, prefix=".tmp-")  # mkstemp は 0600
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(name, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(name)
        raise


def _usage() -> dict:
    path = DATA_DIR / "usage.json"
    try:
        raw = path.read_text()
    except FileNotFoundError:
        return {"month": month(), "chars": 0, "bytes": 0}
    try:
        value = json.loads(raw)
        used = {"month": str(value["month"]), "chars": int(value["chars"]), "bytes": int(value["bytes"])}
        if min(used["chars"], used["bytes"]) < 0:
            raise ValueError
    except (ValueError, KeyError, TypeError):
        raise VoiceError(503, "count", "文字数の記録が読めないので、声を作るのを止めています") from None
    # 月が進んだ時だけ 0 に戻す(時計が戻った時は、そのまま数え続ける)。
    return used if used["month"] >= month() else {"month": month(), "chars": 0, "bytes": 0}


def _add(text: str, sign: int = 1) -> None:
    used = _usage()
    used["chars"] = max(0, used["chars"] + sign * len(text))
    used["bytes"] = max(0, used["bytes"] + sign * len(text.encode()))
    if sign > 0 and (used["chars"] > CHAR_LIMIT or used["bytes"] > BYTE_LIMIT):
        raise VoiceError(429, "limit", "自然な声は、今月の文字数の上限まで使いました")
    _write(DATA_DIR / "usage.json", json.dumps(used).encode())


@contextlib.contextmanager
def _exclusive():
    """中継とコマンドが同時に数えないように、1つずつ通す。"""
    DATA_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    with _lock, open(DATA_DIR / ".lock", "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


# ---- 作る


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """別の場所へ回されても、キーを付けて付いて行かない。"""

    def redirect_request(self, *args, **kwargs):
        return None


def _google(text: str, voice: str, key: str) -> bytes:
    body = {
        "input": {"text": text},
        "voice": {"languageCode": "ja-JP", "name": f"ja-JP-Chirp3-HD-{voice}"},
        "audioConfig": {"audioEncoding": "LINEAR16", "sampleRateHertz": 24000},
    }
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), method="POST")
    request.add_header("Content-Type", "application/json; charset=utf-8")
    request.add_header("X-Goog-Api-Key", key)
    try:
        with urllib.request.build_opener(_NoRedirect).open(request, timeout=TIMEOUT) as response:
            audio = base64.b64decode(json.loads(response.read())["audioContent"])
    except urllib.error.HTTPError as error:
        raise _refused(error) from None
    except (OSError, ValueError, KeyError, TypeError):
        raise VoiceError(502, "network", "Google から声を受け取れませんでした") from None
    if not audio.startswith(b"RIFF"):
        raise VoiceError(502, "network", "Google から届いた声の形が違います")
    return audio


def _refused(error: urllib.error.HTTPError) -> VoiceError:
    reason = ""
    with contextlib.suppress(Exception):
        details = json.loads(error.read())["error"].get("details") or []
        reason = next((str(d["reason"]) for d in details if d.get("reason")), "")
    text = {
        "API_KEY_INVALID": "Google のキーが正しくありません",
        "API_KEY_SERVICE_BLOCKED": "このキーでは Text-to-Speech を使えません(キーの API の制限を見てください)",
        "SERVICE_DISABLED": "Google のプロジェクトで Text-to-Speech API が有効になっていません",
        "BILLING_DISABLED": "Google のプロジェクトに課金の設定がつながっていません",
    }.get(reason, f"Google が声を作れませんでした({error.code})")
    # 4xx は作っていない(請求も無い)ので、呼んだ側が数を戻す。
    return VoiceError(502, "refused" if 400 <= error.code < 500 else "network", text)


def _key() -> str:
    try:
        key = KEY_FILE.read_text().strip()
    except OSError:
        key = ""
    if not key:
        raise VoiceError(503, "no_key", "Google のキーがまだ入っていません")
    return key


def _cached(text: str, voice: str) -> pathlib.Path:
    return DATA_DIR / "cache" / (hashlib.sha256(f"1\n{voice}\n{text}".encode()).hexdigest() + ".wav")


def _trim() -> None:
    """作った音が増えすぎたら、長く使っていないものから消す(自分で作った cache の中だけ)。"""
    files = sorted(((f.stat(), f) for f in (DATA_DIR / "cache").glob("*.wav")), key=lambda x: x[0].st_mtime)
    total = sum(s.st_size for s, _ in files)
    for stat, file in files[:-1]:
        if total <= CACHE_BYTES:
            break
        file.unlink(missing_ok=True)
        total -= stat.st_size


def synthesize(text: str, voice: str = DEFAULT_VOICE) -> bytes:
    text = " ".join(str(text).split())
    if not text or len(text) > MAX_CHARS:
        raise VoiceError(400, "text", f"文は1〜{MAX_CHARS}文字にしてください")
    if voice not in VOICES:
        raise VoiceError(400, "voice", "その名前の声はありません")
    path = _cached(text, voice)
    with _exclusive():
        with contextlib.suppress(FileNotFoundError):
            audio = path.read_bytes()
            os.utime(path)
            return audio
        key = _key()
        _add(text)  # 先に数える。途中で切れて、作られたか分からない時も、数えたままにする。
        try:
            audio = _google(text, voice, key)
        except VoiceError as error:
            if error.code == "refused":
                _add(text, -1)
            raise
        _write(path, audio)
        _trim()
        return audio


def handle(body: object) -> tuple[int, str, bytes]:
    """`POST /tts` の返事。{"text": 話す文, "voice": 声の名前(省略可)} → WAV。失敗は {"error", "code"}。"""
    try:
        if not isinstance(body, dict) or not isinstance(body.get("text"), str):
            raise VoiceError(400, "text", "text がありません")
        return 200, "audio/wav", synthesize(body["text"], str(body.get("voice") or DEFAULT_VOICE))
    except VoiceError as error:
        reply = {"error": error.message, "code": error.code}
        return error.status, "application/json; charset=utf-8", json.dumps(reply, ensure_ascii=False).encode()
    except OSError:
        reply = {"error": "サーバーに声を置けませんでした", "code": "disk"}
        return 500, "application/json; charset=utf-8", json.dumps(reply, ensure_ascii=False).encode()


# ---- 本人・秘書が打つコマンド


def set_key() -> int:
    key = getpass.getpass("Google のキーを貼って Enter(画面には出ません): ").strip()
    if len(key) < 20 or not key.isascii() or any(c.isspace() for c in key):
        print("キーの形ではないようです。何も変えていません。")
        return 1
    try:
        with _exclusive():
            _add("テストです。")
            _google("テストです。", DEFAULT_VOICE, key)
    except VoiceError as error:
        if error.code != "network":
            print(f"使えませんでした: {error.message}。キーは保存していません。")
            return 1
        print(f"確かめられませんでした: {error.message}。キーは保存します。")
    else:
        print("声を作れました。キーを保存します。")
    _write(KEY_FILE, key.encode())
    return 0


def main(args: list[str]) -> int:
    command = args[0] if args else ""
    if command == "set-key":
        return set_key()
    if command == "status":
        used = _usage()
        print(f"{used['month']}: {used['chars']:,} / {CHAR_LIMIT:,} 文字、{used['bytes']:,} / {BYTE_LIMIT:,} バイト")
        print("キー: " + ("あり" if KEY_FILE.exists() else "なし"))
        return 0
    if command == "samples" and len(args) == 2:
        out = pathlib.Path(args[1])
        out.mkdir(parents=True, exist_ok=True)
        for voice in SAMPLES:
            (out / f"{voice}.wav").write_bytes(synthesize(SAMPLE_TEXT, voice))
            print(out / f"{voice}.wav")
        return 0
    print("使い方: tts_voice.py set-key | status | samples 置き場所")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except VoiceError as failure:
        print(failure.message)
        sys.exit(1)
