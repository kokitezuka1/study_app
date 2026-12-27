"""tts_voice.py の試験(Google にはつながず、にせの返事で確かめる)。python3 -m unittest test_tts_voice"""

import base64
import contextlib
import datetime as dt
import io
import json
import pathlib
import stat
import tempfile
import threading
import unittest
import urllib.error
from unittest import mock

import tts_voice as t

KEY = "fake-key-for-tests-0123456789"
WAV = b"RIFF" + b"\0" * 100


class Google:
    """にせの Google。"""

    def __init__(self):
        self.requests, self.fail = [], None

    def open(self, request, timeout=None):
        self.requests.append(request)
        if self.fail:
            raise self.fail
        return contextlib.closing(io.BytesIO(json.dumps({"audioContent": base64.b64encode(WAV).decode()}).encode()))


def refusal(code, reason):
    body = {"error": {"message": f"secret {KEY}", "details": [{"reason": reason}]}}
    return urllib.error.HTTPError(t.URL, code, "x", {}, io.BytesIO(json.dumps(body).encode()))


class VoiceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.google = Google()
        for patch in (
            mock.patch.object(t, "DATA_DIR", self.root / "tts"),
            mock.patch.object(t, "KEY_FILE", self.root / "conf" / "key"),
            mock.patch.object(t.urllib.request, "build_opener", lambda *a: self.google),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def key(self):
        t._write(t.KEY_FILE, KEY.encode())

    def code(self, body):
        status, _, reply = t.handle(body)
        self.assertNotIn(KEY.encode(), reply)
        return status, None if reply.startswith(b"RIFF") else json.loads(reply)["code"]

    def test_makes_once_and_counts_once(self):
        self.key()
        for _ in range(3):
            self.assertEqual(t.handle({"text": "主格の 関係代名詞", "voice": "Aoede"}), (200, "audio/wav", WAV))
        self.assertEqual(len(self.google.requests), 1)
        request = self.google.requests[0]
        self.assertNotIn(KEY, request.full_url)
        self.assertEqual(request.get_header("X-goog-api-key"), KEY)
        sent = json.loads(request.data)
        self.assertEqual(sent["voice"], {"languageCode": "ja-JP", "name": "ja-JP-Chirp3-HD-Aoede"})
        self.assertEqual((t._usage()["chars"], t._usage()["bytes"]), (9, 25))
        # 声が違えば作り直す。
        t.handle({"text": "主格の 関係代名詞"})
        self.assertEqual(len(self.google.requests), 2)

    def test_stops_before_either_limit(self):
        self.key()
        for name, limits in {"chars": (10, 10**6), "bytes": (10**6, 30)}.items():
            with self.subTest(name), mock.patch.multiple(t, CHAR_LIMIT=limits[0], BYTE_LIMIT=limits[1]):
                t._write(t.DATA_DIR / "usage.json", json.dumps({"month": t.month(), "chars": 0, "bytes": 0}).encode())
                before = len(self.google.requests)
                self.assertEqual(self.code({"text": f"{name[0]}あいうえおかきく"})[0], 200)
                self.assertEqual(self.code({"text": f"{name[0]}さしすせそ"}), (429, "limit"))
                self.assertEqual(len(self.google.requests), before + 1, "上限を超える文は送らない")
                self.assertEqual(self.code({"text": f"{name[0]}あいうえおかきく"})[0], 200, "前に作った声は使える")

    def test_new_month_starts_again_but_a_broken_record_stops(self):
        self.key()
        t._write(t.DATA_DIR / "usage.json", json.dumps({"month": "2020-01", "chars": 499_999, "bytes": 1}).encode())
        self.assertEqual(self.code({"text": "あい"})[0], 200)
        self.assertEqual(t._usage()["chars"], 2)
        # 時計が戻っても、0 には戻さない。
        t._write(t.DATA_DIR / "usage.json", json.dumps({"month": "2999-01", "chars": t.CHAR_LIMIT, "bytes": 1}).encode())
        self.assertEqual(self.code({"text": "うえ"}), (429, "limit"))
        for broken in (b"", b"{", b'{"month": "2026-12"}', b'{"month": "2026-12", "chars": -5, "bytes": 0}'):
            t._write(t.DATA_DIR / "usage.json", broken)
            self.assertEqual(self.code({"text": "お"}), (503, "count"))
        self.assertEqual(len(self.google.requests), 1)

    def test_month_is_pacific(self):
        self.assertEqual(t.month(dt.datetime(2027, 1, 1, 7, 59, tzinfo=dt.timezone.utc)), "2026-12")
        self.assertEqual(t.month(dt.datetime(2027, 1, 1, 8, 0, tzinfo=dt.timezone.utc)), "2027-01")

    def test_refused_is_not_counted_but_unknown_is(self):
        self.key()
        self.google.fail = refusal(400, "API_KEY_INVALID")
        self.assertEqual(self.code({"text": "あいう"}), (502, "refused"))
        self.assertEqual(t._usage()["chars"], 0)
        for failure in (refusal(503, ""), TimeoutError()):
            self.google.fail = failure
            self.assertEqual(self.code({"text": "あいう"}), (502, "network"))
        self.assertEqual(t._usage()["chars"], 6)

    def test_bad_requests_and_no_key(self):
        self.assertEqual(self.code({"text": "あ"}), (503, "no_key"))
        for body in (None, [], {}, {"text": 3}, {"text": "  "}, {"text": "あ" * 1001}):
            self.assertEqual(self.code(body), (400, "text"))
        self.assertEqual(self.code({"text": "あ", "voice": "../x"}), (400, "voice"))
        self.assertEqual(self.google.requests, [])

    def test_set_key_checks_first_and_never_shows_it(self):
        def run():
            out = io.StringIO()
            with mock.patch.object(t.getpass, "getpass", lambda _: KEY), contextlib.redirect_stdout(out):
                result = t.main(["set-key"])
            self.assertNotIn(KEY, out.getvalue())
            return result

        self.google.fail = refusal(400, "API_KEY_INVALID")
        self.assertEqual(run(), 1)
        self.assertFalse(t.KEY_FILE.exists())
        self.google.fail = None
        self.assertEqual(run(), 0)
        self.assertEqual(t._key(), KEY)
        self.assertEqual(stat.S_IMODE(t.KEY_FILE.stat().st_mode), 0o600)

    def test_many_at_once_do_not_pass_the_limit(self):
        self.key()
        with mock.patch.object(t, "CHAR_LIMIT", 20):
            threads = [threading.Thread(target=t.handle, args=({"text": f"{i}あいう"},)) for i in range(12)]
            [x.start() for x in threads]
            [x.join() for x in threads]
        self.assertEqual((len(self.google.requests), t._usage()["chars"]), (5, 20))

    def test_old_sounds_are_removed_first(self):
        self.key()
        with mock.patch.object(t, "CACHE_BYTES", 250):
            for text in "あいう":
                t.synthesize(text)
        self.assertEqual(len(list((t.DATA_DIR / "cache").glob("*.wav"))), 2)
        self.assertTrue(t._cached("う", t.DEFAULT_VOICE).exists())

    def test_samples(self):
        self.key()
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(t.main(["samples", str(self.root / "out")]), 0)
        self.assertEqual(sorted(p.stem for p in (self.root / "out").iterdir()), sorted(t.SAMPLES))


if __name__ == "__main__":
    unittest.main()
