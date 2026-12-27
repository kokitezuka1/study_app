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
- 文の中の英語は、同じ名前の英語用の声に読ませて、日本語とつなげる。つなぎ目の黙りは短くそろえる:
  アプリは 0.12 秒より長い黙りを句読点と合わせて線を動かすので、句読点の無いつなぎ目はそれより短くする。
"""

from __future__ import annotations

import array
import base64
import concurrent.futures
import contextlib
import datetime as dt
import fcntl
import getpass
import hashlib
import json
import os
import pathlib
import re
import struct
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

RATE = 24_000
JAPANESE, ENGLISH = "ja-JP", "en-US"
# つなぎ目の黙り(秒)。前の文の終わりの記号で決める。
PAUSES = {"、": 0.25, "，": 0.25, ",": 0.25, "。": 0.45, "．": 0.45, ".": 0.45, "!": 0.45, "！": 0.45, "?": 0.45, "？": 0.45,
          "：": 0.3, ":": 0.3, "；": 0.3, ";": 0.3}
JOIN_PAUSE = 0.02
JOIN_EDGES = 0.06  # つなぎ目の前後に残す、小さい子音の分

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


# ---- 英語と日本語に分ける

_JAPANESE = re.compile(r"[\u3041-\u30ff\u3400-\u9fff々]")
_WORD = r"[A-Za-z][A-Za-z0-9]*(?:['’\-][A-Za-z0-9]+)*"
_ENGLISH = re.compile(rf"{_WORD}(?:[ ,.;:!?'\"()/]+(?:{_WORD}|[0-9]+))*")
_LOWER_WORD = re.compile(r"(?<![A-Za-z])[A-Za-z]*[a-z][A-Za-z]*(?![A-Za-z])")
_CLOSING = "、。，．,.!?！？:：;；)）」』】\"”’'"


def pieces(text: str) -> list[tuple[str, str]]:
    """文を (言葉, 文字) の並びにする。つなげると元の文に戻る。

    英語にするのは、小文字を含む2文字以上の語がある続きだけ(「SVO」「x」「AI」は日本語の声のまま)。
    続きの頭の a や I、間の記号も英語に入れる。後ろの句読点は、前の続きに付ける。"""
    if not _JAPANESE.search(text):
        english = any(len(w) > 1 for w in _LOWER_WORD.findall(text))
        return [(ENGLISH if english else JAPANESE, text)]
    out: list[tuple[str, str]] = []

    def add(language: str, part: str) -> None:
        if not part:
            return
        if out and (out[-1][0] == language or not _speaks(part)):
            out[-1] = (out[-1][0], out[-1][1] + part)
        else:
            out.append((language, part))

    at = 0
    for match in _ENGLISH.finditer(text):
        if not any(len(w) > 1 for w in _LOWER_WORD.findall(match[0])):
            continue
        add(JAPANESE, text[at : match.start()])
        end = match.end()
        while end < len(text) and text[end] in _CLOSING + " ":
            end += 1
        add(ENGLISH, text[match.start() : end])
        at = end
    add(JAPANESE, text[at:])
    # 文の頭の「(」や「「」だけの切れはしは、次の続きに付ける。
    if len(out) > 1 and not _speaks(out[0][1]):
        out[:2] = [(out[1][0], out[0][1] + out[1][1])]
    return out


def _speaks(part: str) -> bool:
    """声になる字があるか。"""
    return any(c.isalnum() for c in part)


_TO_ENGLISH = str.maketrans({"、": ",", "，": ",", "。": ".", "．": ".", "！": "!", "？": "?", "：": ":", "；": ";",
                             "「": '"', "」": '"', "『": '"', "』": '"', "（": "(", "）": ")", "’": "'"})

# 英語のすぐ後ろの切れはしだけを渡すと読み違える字。「は」は助詞なので「わ」、「節」は「せつ」。
_PARTICLE = re.compile(r"は(?!い[、。！]|じめ|じま|っきり|ずだ|ずで|ずの|ずが|やい|やく)|へ(?!ん|た|や|ら|り)")
_ONE_KANJI = re.compile(r"[節形句文人語詞](?![\u3400-\u9fff々])")
_READING = {"節": "せつ", "形": "けい", "句": "く", "文": "ぶん", "人": "ひと", "語": "ご", "詞": "し"}


def spoken(split: list[tuple[str, str]]) -> list[tuple[str, str]]:
    """声に頼む文字。英語には英語の記号で渡し(「、」で終わる語も、続きのある読み方になる)、日本語の頭は読みを直す。"""
    out = []
    for i, (language, part) in enumerate(split):
        part = part.strip()
        if language == ENGLISH:
            part = part.translate(_TO_ENGLISH)
        elif i > 0:
            if _PARTICLE.match(part):
                part = {"は": "わ", "へ": "え"}[part[0]] + part[1:]
            elif _ONE_KANJI.match(part):
                part = _READING[part[0]] + part[1:]
        out.append((language, part))
    return out


# ---- 音をつなぐ


def _samples(wav: bytes) -> array.array:
    """WAV(16ビット・1つの音)の中身。"""
    at = 12
    if wav[:4] == b"RIFF" and wav[8:12] == b"WAVE":
        while at + 8 <= len(wav):
            name, size = wav[at : at + 4], struct.unpack_from("<I", wav, at + 4)[0]
            if name == b"fmt " and struct.unpack_from("<HHIIHH", wav, at + 8)[1:3] + (wav[at + 22],) != (1, RATE, 16):
                break
            if name == b"data":
                body = wav[at + 8 : at + 8 + size]
                sound = array.array("h", body[: len(body) // 2 * 2])
                if sys.byteorder == "big":
                    sound.byteswap()
                return sound
            at += 8 + size + size % 2
    raise VoiceError(502, "network", "Google から届いた声の形が違います")


def _wav(sound: array.array) -> bytes:
    if sys.byteorder == "big":
        sound = sound[:]
        sound.byteswap()
    body = sound.tobytes()
    return struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(body), b"WAVE", b"fmt ", 16, 1, 1, RATE, RATE * 2, 2, 16,
                       b"data", len(body)) + body


def _levels(sound: array.array) -> list[float]:
    """10ミリ秒ごとの大きさ。"""
    step = RATE // 100
    return [(sum(v * v for v in part) / len(part)) ** 0.5 for part in (sound[i : i + step] for i in range(0, len(sound), step))]


def _voiced(sound: array.array) -> tuple[int, int, float]:
    """声の出ている始まりと終わり(標本の番号)と、ふつうの大きさ。"""
    levels = _levels(sound)
    if not levels:
        return 0, 0, 0.0
    loud = sorted(levels, reverse=True)
    limit = max(loud[len(loud) // 10] * 0.05, 30)  # アプリ(ExplainWave)と同じ数え方
    on = [i for i, v in enumerate(levels) if v > limit]
    if not on:
        return 0, len(sound), 0.0
    talking = sorted(levels[i] for i in on)
    step = RATE // 100
    # 小さい子音を切らないように、前後を少し残す(合わせて 0.06 秒)。
    return max(on[0] - 3, 0) * step, min((on[-1] + 4) * step, len(sound)), talking[len(talking) // 2]


def join(parts: list[tuple[str, array.array]]) -> array.array:
    """(文字, 音) をつなぐ。つなぎ目の黙りをそろえ、大きさを日本語に寄せる(最初の声に合わせる)。"""
    if len(parts) == 1:
        return parts[0][1]
    spans = [_voiced(sound) for _, sound in parts]
    longest = max(range(len(parts)), key=lambda i: spans[i][1] - spans[i][0])
    target = spans[longest][2]
    out = array.array("h")
    joints: list[tuple[int, float]] = []  # つなぎ目の位置と、そこに置きたい黙りの長さ
    fade = RATE // 200
    for i, ((text, sound), (start, end, level)) in enumerate(zip(parts, spans)):
        first, last = i == 0, i == len(parts) - 1
        part = sound[0 if first else start : len(sound) if last else end]
        gain = min(max(target / level, 0.6), 1.6) if level and target else 1.0
        gain = min(gain, 32_000 / max(max(part, default=1), -min(part, default=-1), 1))
        if abs(gain - 1) > 0.05:
            part = array.array("h", (int(v * gain) for v in part))
        # つなぎ目で「プツッ」と鳴らないように、端だけなだらかにする。
        for k in range(min(fade, len(part))):
            if not first:
                part[k] = part[k] * k // fade
            if not last:
                part[-1 - k] = part[-1 - k] * k // fade
        out.extend(part)
        if not last:
            end_mark = next((c for c in reversed(text.rstrip()) if c not in "」』)）】\"”’'"), "")
            pause = PAUSES.get(end_mark, JOIN_PAUSE)
            out.extend(array.array("h", bytes(2 * int(RATE * pause))))
            joints.append((len(out) - 1, pause))
    # 息の音などで黙りが長くなった所を詰める(アプリと同じ大きさの見方で、全体に比べて小さい所)。
    levels, step = _levels(out), RATE // 100
    limit = max(sorted(levels, reverse=True)[len(levels) // 10] * 0.05, 30)
    for at, pause in reversed(joints):
        low = high = at // step
        while low > 0 and levels[low - 1] <= limit:
            low -= 1
        while high + 1 < len(levels) and levels[high + 1] <= limit:
            high += 1
        extra = (high + 1 - low) - round((pause + JOIN_EDGES) * 100)
        if extra > 0 and levels[at // step] <= limit:
            middle = (low + high + 1 - extra) // 2 * step
            del out[middle : middle + extra * step]
    return out


# ---- 作る


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """別の場所へ回されても、キーを付けて付いて行かない。"""

    def redirect_request(self, *args, **kwargs):
        return None


def _google(text: str, voice: str, key: str, language: str = JAPANESE) -> bytes:
    body = {
        "input": {"text": text},
        "voice": {"languageCode": language, "name": f"{language}-Chirp3-HD-{voice}"},
        "audioConfig": {"audioEncoding": "LINEAR16", "sampleRateHertz": RATE},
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


def _cached(text: str, voice: str, language: str = JAPANESE) -> pathlib.Path:
    # 日本語の声に頼む中身は前の版と同じなので、日本語だけの文は、前に作った音をそのまま使える。
    name = voice if language == JAPANESE else f"{language}-{voice}"
    return DATA_DIR / "cache" / (hashlib.sha256(f"1\n{name}\n{text}".encode()).hexdigest() + ".wav")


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
    split = pieces(text)
    if len(split) == 1 and split[0][0] == JAPANESE:
        return _make(split, voice)[0]
    sounds = [_samples(audio) for audio in _make(spoken(split), voice)]
    return _wav(join([(part, sound) for (_, part), sound in zip(split, sounds)]))


def _make(asked: list[tuple[str, str]], voice: str) -> list[bytes]:
    """(言葉, 文字) ごとの音。無いものだけを、まとめて数えてから作る。"""
    paths = [_cached(text, voice, language) for language, text in asked]
    found: dict[pathlib.Path, bytes] = {}
    with _exclusive():
        missing: dict[pathlib.Path, tuple[str, str]] = {}
        for path, piece in zip(paths, asked):
            try:
                found[path] = path.read_bytes()
                os.utime(path)
            except FileNotFoundError:
                missing[path] = piece
        if missing:
            key = _key()
            _add("".join(text for _, text in missing.values()))  # 先に数える。作られたか分からない時も、数えたまま。
            failure: VoiceError | None = None
            with concurrent.futures.ThreadPoolExecutor(4) as pool:
                jobs = {path: pool.submit(_google, text, voice, key, language) for path, (language, text) in missing.items()}
                for path, job in jobs.items():
                    try:
                        found[path] = job.result()
                        _write(path, found[path])
                    except VoiceError as error:
                        if error.code == "refused":
                            _add(missing[path][1], -1)
                        failure = failure or error
            _trim()
            if failure:
                raise failure
    return [found[path] for path in paths]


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
    if command == "try" and len(args) in (3, 4):
        voice = args[3] if len(args) == 4 else DEFAULT_VOICE
        audio = synthesize(args[1], voice)
        pathlib.Path(args[2]).write_bytes(audio)
        for language, part in pieces(" ".join(args[1].split())):
            print(f"{language}: {part}")
        print(f"{len(_samples(audio)) / RATE:.2f} 秒 → {args[2]}")
        return 0
    print("使い方: tts_voice.py set-key | status | samples 置き場所 | try 文 置き場所.wav [声]")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except VoiceError as failure:
        print(failure.message)
        sys.exit(1)
