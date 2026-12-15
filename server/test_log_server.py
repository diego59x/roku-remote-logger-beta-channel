"""Tests for LogLocalServer.py. Run: python3 -m unittest discover -s server -v"""

import contextlib
import glob
import http.client
import io
import json
import os
import shutil
import socket
import tempfile
import threading
import unittest

import LogLocalServer
from LogLocalServer import MAX_BODY, LogServer, printable


def batch(sid, seqs, dropped=0, model="4802X"):
    return {
        "v": 1,
        "session": {
            "id": sid,
            "startedAt": 1794480000000,
            "app": {"id": "dev", "title": "Beta A", "version": "4.12.0", "build": "381"},
            "device": {"model": model, "os": "15.0.4", "locale": "en_US"},
            "tags": {"tester": "qa-01"},
        },
        "dropped": dropped,
        "entries": [
            {"seq": s, "t": 1794480012345 + s, "lvl": "info", "tag": "PlayerScreen", "msg": "entry %d" % s,
             "data": {"state": "playing"}}
            for s in seqs
        ],
    }


class LogServerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.log_dir = tempfile.mkdtemp()
        cls.server = LogServer(("127.0.0.1", 0), cls.log_dir)
        cls.port = cls.server.server_address[1]
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        shutil.rmtree(cls.log_dir)

    def request(self, method, path, body=None):
        """Send a request; return (status, response text, console output)."""
        if isinstance(body, dict):
            body = json.dumps(body)
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            conn.request(method, path, body=body, headers={"Content-Type": "application/json"})
            resp = conn.getresponse()
            text = resp.read().decode()
        conn.close()
        return resp.status, text, out.getvalue()

    def session_lines(self, sid):
        files = glob.glob(os.path.join(self.log_dir, "*_%s.jsonl" % sid))
        self.assertEqual(len(files), 1, files)
        with open(files[0], encoding="utf-8") as f:
            return [r for r in map(json.loads, f) if "session" not in r]

    def test_session_record_first(self):
        self.request("POST", "/v1/logs", batch("ident1", [1]))
        self.request("POST", "/v1/logs", batch("ident1", [2]))
        path = glob.glob(os.path.join(self.log_dir, "*_ident1.jsonl"))[0]
        with open(path, encoding="utf-8") as f:
            records = [json.loads(line) for line in f]
        self.assertEqual(len([r for r in records if "session" in r]), 1)
        first = records[0]
        self.assertEqual(first["session"]["app"]["id"], "dev")
        self.assertEqual(first["session"]["app"]["title"], "Beta A")
        self.assertEqual(first["session"]["tags"], {"tester": "qa-01"})
        self.assertEqual(first["client"], "127.0.0.1")
        self.assertIn("received", first)

    def test_session_record_not_repeated_after_restart(self):
        self.request("POST", "/v1/logs", batch("restart1", [1]))
        del self.server.sessions["restart1"]  # what a server restart forgets
        self.request("POST", "/v1/logs", batch("restart1", [2]))
        path = glob.glob(os.path.join(self.log_dir, "*_restart1.jsonl"))[0]
        with open(path, encoding="utf-8") as f:
            records = [json.loads(line) for line in f]
        self.assertEqual(["session" in r for r in records], [True, False, False])

    def test_health_check(self):
        status, text, _ = self.request("GET", "/")
        self.assertEqual(status, 200)
        self.assertIn("running", text)

    def test_valid_batch(self):
        status, _, console = self.request("POST", "/v1/logs", batch("valid1", [1, 2]))
        self.assertEqual(status, 204)
        lines = self.session_lines("valid1")
        self.assertEqual([l["seq"] for l in lines], [1, 2])
        self.assertEqual(lines[0]["session_id"], "valid1")
        self.assertIn("received", lines[0])
        self.assertEqual(lines[0]["data"], {"state": "playing"})
        self.assertIn('== session valid1 | app dev "Beta A" 4.12.0 (381) | device 4802X OS 15.0.4 at 127.0.0.1', console)
        self.assertRegex(console, r'\d\d:\d\d:\d\d\.\d{3} INFO  PlayerScreen: entry 1 \{"state": "playing"\}')
        self.assertTrue(os.path.basename(glob.glob(os.path.join(self.log_dir, "*_valid1.jsonl"))[0])
                        .endswith("_4802X_valid1.jsonl"))

    def test_invalid_json(self):
        status, _, _ = self.request("POST", "/v1/logs", "{not json")
        self.assertEqual(status, 400)

    def test_wrong_version(self):
        b = batch("v2", [1])
        b["v"] = 2
        status, text, _ = self.request("POST", "/v1/logs", b)
        self.assertEqual(status, 400)
        self.assertIn("v=1", text)

    def test_missing_fields(self):
        for b in ({"v": 1, "session": {"id": 5}, "entries": []},
                  {"v": 1, "session": {"id": "x"}, "entries": {}},
                  {"v": 1, "session": {"id": "x"}, "entries": [{"msg": "no seq"}]},
                  [1, 2]):
            status, _, _ = self.request("POST", "/v1/logs", json.dumps(b))
            self.assertEqual(status, 400, b)

    def test_oversized_refused_before_body(self):
        # Announce a large body but send none: the server must answer without waiting for it.
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as s:
            s.sendall(b"POST /v1/logs HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\n"
                      b"Content-Length: %d\r\n\r\n" % (MAX_BODY + 1))
            self.assertTrue(s.recv(1024).startswith(b"HTTP/1.0 413"))

    def test_negative_length_refused(self):
        # read(-1) would read to EOF with no cap, so a negative length must be refused up front.
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as s:
            s.sendall(b"POST /v1/logs HTTP/1.1\r\nHost: x\r\nContent-Length: -1\r\n\r\n")
            self.assertTrue(s.recv(1024).startswith(b"HTTP/1.0 400"))

    def test_duplicate_batch_written_once(self):
        self.request("POST", "/v1/logs", batch("dup1", [1, 2, 3]))
        status, _, console = self.request("POST", "/v1/logs", batch("dup1", [2, 3, 4]))
        self.assertEqual(status, 204)
        self.assertEqual([l["seq"] for l in self.session_lines("dup1")], [1, 2, 3, 4])
        self.assertNotIn("entry 2", console)

    def test_dropped_reported(self):
        self.request("POST", "/v1/logs", batch("drop1", [1, 2]))
        status, _, console = self.request("POST", "/v1/logs", batch("drop1", [8, 9], dropped=5))
        self.assertEqual(status, 204)
        self.assertIn("device dropped 5 entries", console)
        self.assertIn("seq jumped from 2 to 8, 5 missing", console)
        notices = [l for l in self.session_lines("drop1") if l["tag"] == "remote-logger"]
        self.assertEqual([n["data"] for n in notices],
                         [{"dropped": 5}, {"from": 2, "to": 8, "missing": 5}])
        # A retry of the same batch is not reported again.
        _, _, console = self.request("POST", "/v1/logs", batch("drop1", [8, 9], dropped=5))
        self.assertNotIn("dropped", console)

    def test_unknown_path_and_method(self):
        self.assertEqual(self.request("POST", "/log", "hello")[0], 404)
        self.assertEqual(self.request("GET", "/v1/logs")[0], 404)
        self.assertEqual(self.request("PUT", "/v1/logs", "{}")[0], 404)

    def test_console_escapes_control_characters(self):
        b = batch("esc1", [1])
        b["entries"][0]["tag"] = "T\x1b]0;owned\x07"
        b["entries"][0]["msg"] = "m\x1b[2J\x9b"
        status, _, console = self.request("POST", "/v1/logs", b)
        self.assertEqual(status, 204)
        self.assertNotIn("\x1b", console)
        self.assertNotIn("\x9b", console)
        self.assertIn("T\\x1b]0;owned\\x07: m\\x1b[2J\\x9b", console)
        self.assertEqual(printable("tab\there"), "tab\\x09here")

    def test_lone_surrogate_written(self):
        body = json.dumps(batch("surr1", [1])).replace('"entry 1"', '"bad \\ud800 text"')
        status, _, _ = self.request("POST", "/v1/logs", body)
        self.assertEqual(status, 204)
        self.assertEqual(len(self.session_lines("surr1")), 1)

    def test_oldest_session_forgotten(self):
        limit = LogLocalServer.MAX_SESSIONS
        LogLocalServer.MAX_SESSIONS = 2
        try:
            for sid in ("cap1", "cap2"):
                self.request("POST", "/v1/logs", batch(sid, [1]))
            self.request("POST", "/v1/logs", batch("cap1", [2]))  # cap1 is still sending
            self.request("POST", "/v1/logs", batch("cap3", [1]))
            self.assertEqual(list(self.server.sessions), ["cap1", "cap3"])
            self.request("POST", "/v1/logs", batch("cap2", [2]))  # cap2 returns after being forgotten
            self.assertEqual([l["seq"] for l in self.session_lines("cap2")], [1, 2])
        finally:
            LogLocalServer.MAX_SESSIONS = limit

    def test_non_json_constants_refused(self):
        body = json.dumps(batch("nan1", [1])).replace('"playing"', "NaN")
        status, _, _ = self.request("POST", "/v1/logs", body)
        self.assertEqual(status, 400)

    def test_overflowing_number_refused(self):
        body = json.dumps(batch("inf1", [1])).replace('"playing"', "1e999")
        status, _, _ = self.request("POST", "/v1/logs", body)
        self.assertEqual(status, 400)

    def test_deep_nesting_answered(self):
        # Deep data inside an entry passes validate, so this reaches the parser and the writer.
        body = json.dumps(batch("deep1", [1])).replace('"playing"', "[" * 100000 + "]" * 100000)
        status, _, _ = self.request("POST", "/v1/logs", body)
        self.assertIn(status, (204, 400))  # parsed and written, or refused; never left without a reply

    def test_filename_sanitised(self):
        status, _, _ = self.request("POST", "/v1/logs", batch("../../evil", [1], model="../../x"))
        self.assertEqual(status, 204)
        names = os.listdir(self.log_dir)
        hostile = [n for n in names if "evil" in n]
        self.assertEqual(len(hostile), 1, names)
        self.assertNotIn("/", hostile[0])
        self.assertNotIn("..", hostile[0])
        self.assertTrue(hostile[0].endswith("_______x_______evil.jsonl"), hostile[0])


if __name__ == "__main__":
    unittest.main()
