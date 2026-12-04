#!/usr/bin/env python3
"""Tests for editor_server.py HTTP Range /artifacts/* streaming and /live/ publishing."""
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
SERVER = REPO / "tools" / "editor_server.py"


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class EditorServerArtifactsAndLiveTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="isonim-artifacts-test-")
        self.root = Path(self.tmp.name)
        self.static_dir = self.root / "dist"
        self.project_dir = self.root / "proj"
        self.static_dir.mkdir()
        (self.static_dir / "index.html").write_text("<html><head></head><body>Editor</body></html>")
        (self.project_dir / ".isonim" / "artifacts").mkdir(parents=True)
        self.sample_bytes = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" * 16
        (self.project_dir / ".isonim" / "artifacts" / "demo.mp4").write_bytes(self.sample_bytes)
        (self.project_dir / ".isonim" / "source-project.json").write_text(json.dumps({
            "workspace": "sunroom-bakehouse",
            "title": "Sunroom Bakehouse",
            "catalog": ".isonim/catalog.json",
            "build": ["true"],
            "fixtures": [],
        }))
        (self.project_dir / ".isonim" / "catalog.json").write_text(json.dumps({
            "stories": [{
                "group": "Pages", "name": "Home", "kind": "page",
                "documentHtml": "<!doctype html><html><body><h1>Sunroom Live</h1></body></html>"
            }]
        }))
        self.port = free_port()
        self.proc = subprocess.Popen(
            [
                sys.executable, str(SERVER),
                "--directory", str(self.static_dir),
                "--project-root", str(self.project_dir),
                "--port", str(self.port),
                "--bind", "127.0.0.1",
                "--daemon-url", "http://127.0.0.1:1",
            ],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            try:
                conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=1)
                conn.request("GET", "/")
                r = conn.getresponse()
                r.read()
                conn.close()
                if r.status == 200:
                    return
            except OSError:
                time.sleep(0.05)
        self.fail("editor_server did not start in time")

    def tearDown(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        self.tmp.cleanup()

    def test_artifacts_range_206_and_traversal_blocked(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("GET", "/artifacts/demo.mp4", headers={"Range": "bytes=10-29"})
        res = conn.getresponse()
        body = res.read()
        self.assertEqual(res.status, 206)
        self.assertEqual(res.getheader("Content-Type"), "video/mp4")
        self.assertEqual(res.getheader("Accept-Ranges"), "bytes")
        self.assertEqual(res.getheader("Content-Range"), f"bytes 10-29/{len(self.sample_bytes)}")
        self.assertEqual(body, self.sample_bytes[10:30])

        conn.request("GET", "/artifacts/demo.mp4")
        full = conn.getresponse()
        full_body = full.read()
        self.assertEqual(full.status, 200)
        self.assertEqual(full_body, self.sample_bytes)

        conn.request("GET", "/artifacts/../source-project.json")
        trav = conn.getresponse()
        trav.read()
        self.assertEqual(trav.status, 404)
        conn.close()

    def test_publish_and_live_storefront_route(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("POST", "/api/editor/publish")
        pub = conn.getresponse()
        payload = json.loads(pub.read().decode())
        self.assertEqual(pub.status, 200)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["url"], "/live/")
        self.assertEqual(payload["domain"], "sunroom.isonim.app")

        conn.request("GET", "/live/")
        live = conn.getresponse()
        html = live.read().decode()
        self.assertEqual(live.status, 200)
        self.assertIn("Sunroom Live", html)
        conn.close()


if __name__ == "__main__":
    unittest.main()
