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

    def test_app_backend_proxy_and_live_admin_route(self):
        # Create a tiny real backend server script and register it in source-project.json
        backend_script = self.project_dir / "mini_backend.py"
        backend_script.write_text(
            "import http.server, json, sys\n"
            "STATE = {'items': [{'id': 'cardamom-knots', 'name': 'Cardamom Knots', 'soldOut': False}]}\n"
            "class H(http.server.BaseHTTPRequestHandler):\n"
            "    def log_message(self, *a): pass\n"
            "    def do_GET(self):\n"
            "        data = json.dumps(STATE).encode()\n"
            "        self.send_response(200); self.send_header('Content-Type', 'application/json')\n"
            "        self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)\n"
            "    def do_POST(self):\n"
            "        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', '0'))))\n"
            "        for it in STATE['items']:\n"
            "            if it['id'] == body.get('id'):\n"
            "                it['soldOut'] = not it['soldOut']\n"
            "        data = json.dumps({'ok': True, 'items': STATE['items']}).encode()\n"
            "        self.send_response(200); self.send_header('Content-Type', 'application/json')\n"
            "        self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)\n"
            "import os\n"
            f"open({str(self.project_dir / 'backend.pid')!r}, 'w').write(str(os.getpid()))\n"
            "port = int(sys.argv[1])\n"
            "http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()\n",
            encoding="utf-8",
        )
        manifest_path = self.project_dir / ".isonim" / "source-project.json"
        manifest = json.loads(manifest_path.read_text())
        manifest["appBackend"] = {
            "command": [sys.executable, str(backend_script), "{port}"],
            "apiPrefixes": ["/api/inventory"],
        }
        manifest_path.write_text(json.dumps(manifest))

        live_dir = self.project_dir / ".isonim" / "live"
        live_dir.mkdir(parents=True, exist_ok=True)
        (live_dir / "admin.html").write_text("<!doctype html><html><body><h1>Counter Admin</h1></body></html>")

        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        conn.request("GET", "/api/inventory")
        r1 = conn.getresponse()
        d1 = json.loads(r1.read().decode())
        self.assertEqual(r1.status, 200)
        self.assertFalse(d1["items"][0]["soldOut"])

        payload = json.dumps({"id": "cardamom-knots"}).encode()
        conn.request("POST", "/api/inventory/toggle", body=payload, headers={"Content-Type": "application/json"})
        r2 = conn.getresponse()
        d2 = json.loads(r2.read().decode())
        self.assertEqual(r2.status, 200)
        self.assertTrue(d2["ok"])
        self.assertTrue(d2["items"][0]["soldOut"])

        conn.request("GET", "/live/admin")
        r3 = conn.getresponse()
        admin_html = r3.read().decode()
        self.assertEqual(r3.status, 200)
        self.assertIn("Counter Admin", admin_html)
        conn.close()

        # The launcher owns the backend it started: stopping the launcher
        # ends it, through the backend's own supervisor.
        backend = int((self.project_dir / "backend.pid").read_text())
        self.proc.terminate()
        self.proc.wait(timeout=10)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            try:
                os.kill(backend, 0)
            except ProcessLookupError:
                break
            time.sleep(0.05)
        else:
            self.fail("the app backend outlived the launcher that started it")

    def test_project_assets_and_no_vector_symbol_sidecar(self):
        assets_dir = self.project_dir / "assets"
        assets_dir.mkdir(parents=True, exist_ok=True)
        (assets_dir / "hero.jpg").write_bytes(b"\xff\xd8\xff\xe0HERO_BYTES")

        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("GET", "/assets/hero.jpg")
        r1 = conn.getresponse()
        body = r1.read()
        self.assertEqual(r1.status, 200)
        self.assertEqual(body, b"\xff\xd8\xff\xe0HERO_BYTES")

        conn.request("GET", "/assets/../source-project.json")
        r2 = conn.getresponse()
        r2.read()
        self.assertEqual(r2.status, 404)

        # A vector symbol edit is a source edit, journalled and written
        # through the project's writer by the editor; the server keeps no
        # sidecar copy of it under .isonim/vector-symbols.
        svg_payload = json.dumps({
            "name": "SunroomMark",
            "svgContent": '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><circle cx="32" cy="32" r="20" fill="#D98A54"/></svg>',
        }).encode()
        conn.request("POST", "/api/editor/vector-symbol", body=svg_payload, headers={"Content-Type": "application/json"})
        r3 = conn.getresponse()
        r3.read()
        self.assertNotEqual(r3.status, 200)
        self.assertFalse((self.project_dir / ".isonim" / "vector-symbols").exists())
        conn.close()


if __name__ == "__main__":
    unittest.main()
