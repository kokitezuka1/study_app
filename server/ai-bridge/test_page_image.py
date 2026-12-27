"""page_image.py の試験(にせの PocketBase で)。 python3 -m unittest test_page_image"""
import base64
import datetime as dt
import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

import page_image as p

JPEG = b"\xff\xd8\xff\xe0" + b"x" * 5000


class Fake(BaseHTTPRequestHandler):
    kv, blobs, files, deleted = {}, {}, {}, []

    def log_message(self, *a):
        pass

    def _send(self, code, body=b"{}"):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.headers.get("X-Printnote-Key") != "k":
            return self._send(403)
        path = urlparse(self.path).path
        parts = path.strip("/").split("/")
        if path == "/api/collections/blobs/records":
            return self._send(200, json.dumps({"items": list(self.blobs.values())}).encode())
        if parts[1] == "files":
            return self._send(200, self.files[parts[3]]) if parts[3] in self.files else self._send(404)
        table = {"kv": self.kv, "blobs": self.blobs}[parts[2]]
        row = table.get(parts[4])
        return self._send(200, json.dumps(row).encode()) if row else self._send(404)

    def do_DELETE(self):
        rid = self.path.rsplit("/", 1)[1]
        Fake.deleted.append(rid)
        self.blobs.pop(rid, None)
        self.files.pop(rid, None)
        self._send(204, b"")


class Tests(unittest.TestCase):
    def setUp(self):
        Fake.kv, Fake.blobs, Fake.files, Fake.deleted = {}, {}, {}, []
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Fake)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def put(self, blob, body=JPEG, minutes=0):
        rid = p.record_id("b:" + blob)
        made = dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=minutes)
        Fake.blobs[rid] = {"id": rid, "key": blob, "file": "a_b.jpg", "created": made.strftime("%Y-%m-%d %H:%M:%S.000Z")}
        Fake.files[rid] = body
        return rid

    def result(self, command, data, state="done"):
        Fake.kv[p.record_id("k:secretary:appres:" + command)] = {"data": {"state": state, "data": data}}

    def test_image_is_returned_once_and_removed(self):
        rid = self.put("duet-page/1.jpg")
        self.result("c-1", {"image": {"blob": "duet-page/1.jpg"}})
        got = p.take(self.base, "k", "c-1")
        self.assertEqual((got["type"], got["mimeType"]), ("image", "image/jpeg"))
        self.assertEqual(base64.b64decode(got["data"]), JPEG)
        self.assertEqual(Fake.deleted, [rid])
        self.assertIsNone(p.take(self.base, "k", "c-1"))

    def test_other_results_and_other_blobs_are_left_alone(self):
        rid = self.put("secretary/other.pdf", minutes=999)
        self.result("c-1", {"notes": []})
        self.result("c-2", {"image": {"blob": "secretary/other.pdf"}})
        self.result("c-3", {"image": "text"})
        for command in ("c-1", "c-2", "c-3", "c-none"):
            self.assertIsNone(p.take(self.base, "k", command))
        self.assertIn(rid, Fake.blobs)
        self.assertEqual(Fake.deleted, [])

    def test_not_an_image_is_dropped(self):
        self.put("duet-page/1.jpg", b"<html>")
        self.result("c-1", {"image": {"blob": "duet-page/1.jpg"}})
        self.assertIsNone(p.take(self.base, "k", "c-1"))
        self.assertEqual(Fake.blobs, {})

    def test_old_images_are_swept_and_new_ones_stay(self):
        old, new = self.put("duet-page/old.jpg", minutes=11), self.put("duet-page/new.jpg", minutes=2)
        self.assertEqual(p.sweep(self.base, "k"), 1)
        self.assertEqual(Fake.deleted, [old])
        self.assertIn(new, Fake.blobs)

    def test_no_connection_or_wrong_key_gives_none(self):
        self.assertIsNone(p.take("http://127.0.0.1:9", "k", "c-1"))
        self.assertIsNone(p.take(self.base, "wrong", "c-1"))


if __name__ == "__main__":
    unittest.main()
