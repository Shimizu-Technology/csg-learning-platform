#!/usr/bin/env python3
"""Unit and local stub-server tests for scripts/hafa and scripts/hafa-wrapper."""

from __future__ import annotations

import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import socketserver
import stat
import subprocess
import tempfile
import threading
import unittest
from contextlib import redirect_stderr, redirect_stdout
from typing import Any, Callable
from unittest import mock

SCRIPTS_DIR = os.path.dirname(os.path.abspath(__file__))
HAFA_PATH = os.path.join(SCRIPTS_DIR, "hafa")
WRAPPER_PATH = os.path.join(SCRIPTS_DIR, "hafa-wrapper")

loader = importlib.machinery.SourceFileLoader("hafa_cli", HAFA_PATH)
spec = importlib.util.spec_from_loader("hafa_cli", loader)
hafa = importlib.util.module_from_spec(spec)
loader.exec_module(hafa)


class _StubServer:
    """Minimal local HTTP server for testing scripts/hafa over real TCP/urllib."""

    def __init__(self, handler_fn: Callable[[dict[str, Any], http.server.BaseHTTPRequestHandler], None]):
        self.requests: list[dict[str, Any]] = []
        server_ref = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, format: str, *args: Any) -> None:
                return

            def _handle(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(length).decode("utf-8") if length > 0 else ""
                body = json.loads(raw) if raw.strip() else None
                record = {
                    "method": self.command,
                    "path": self.path,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "body": body,
                }
                server_ref.requests.append(record)
                handler_fn(record, self)

            do_GET = _handle
            do_POST = _handle
            do_PATCH = _handle

        class ReusableTCPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
            allow_reuse_address = True
            daemon_threads = True

        self._httpd = ReusableTCPServer(("127.0.0.1", 0), Handler)
        self.port = self._httpd.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)

    def __enter__(self) -> "_StubServer":
        self._thread.start()
        return self

    def __exit__(self, *args: Any) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=2)


def _send_json(handler: http.server.BaseHTTPRequestHandler, status: int, payload: Any, headers: dict[str, str] | None = None) -> None:
    encoded = json.dumps(payload).encode("utf-8")
    handler.send_response(status)
    handler.send_header("Content-Type", "application/json")
    handler.send_header("Content-Length", str(len(encoded)))
    for k, v in (headers or {}).items():
        handler.send_header(k, v)
    handler.end_headers()
    handler.wfile.write(encoded)


class HafaCliTest(unittest.TestCase):
    def setUp(self) -> None:
        self.env_patch = mock.patch.dict(
            os.environ,
            {"HAFA_API_KEY": "csg_ap_" + "a" * 64, "HAFA_API_URL": "http://127.0.0.1:3999"},
            clear=False,
        )
        self.env_patch.start()
        self.sleep_patch = mock.patch.object(hafa.time, "sleep")
        self.sleep_patch.start()

    def tearDown(self) -> None:
        self.sleep_patch.stop()
        self.env_patch.stop()

    def run_cli(self, argv: list[str], stdin_text: str = "", api_url: str | None = None) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        env_ctx = mock.patch.dict(os.environ, {"HAFA_API_URL": api_url}, clear=False) if api_url else mock.nullcontext()
        with env_ctx, mock.patch("sys.stdin", io.StringIO(stdin_text)):
            with redirect_stdout(out), redirect_stderr(err):
                code = hafa.main(argv)
        return code, out.getvalue(), err.getvalue()

    def test_wrapper_injects_key_for_help_subcommand(self) -> None:
        zsh = shutil.which("zsh")
        if not zsh:
            self.skipTest("zsh not installed")

        with tempfile.TemporaryDirectory() as tmp_home:
            key_dir = os.path.join(tmp_home, ".config", "shimizu-technology")
            os.makedirs(key_dir, exist_ok=True)
            key_path = os.path.join(key_dir, "hafa-api-key")
            fake_key = "csg_ap_" + "f" * 64
            with open(key_path, "w", encoding="utf-8") as fh:
                fh.write(fake_key + "\n")
            os.chmod(key_path, 0o600)

            fake_bin = os.path.join(tmp_home, "fake-hafa")
            with open(fake_bin, "w", encoding="utf-8") as fh:
                fh.write("#!/bin/sh\nprintf 'KEY=%s ARGS=%s\\n' \"${HAFA_API_KEY:-}\" \"$*\"\n")
            os.chmod(fake_bin, os.stat(fake_bin).st_mode | stat.S_IXUSR)

            base_env = {
                "HOME": tmp_home,
                "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                "HAFA_BIN": fake_bin,
            }

            proc = subprocess.run(
                [zsh, WRAPPER_PATH, "help", "list"],
                env=base_env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(proc.stdout.strip(), f"KEY={fake_key} ARGS=help list")

            # --help and health should still run without injecting a key
            proc_flag = subprocess.run(
                [zsh, WRAPPER_PATH, "--help"],
                env=base_env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_flag.returncode, 0, proc_flag.stderr)
            self.assertEqual(proc_flag.stdout.strip(), "KEY= ARGS=--help")

    def test_submissions_grade_requires_base_updated_at_with_yes_and_dry_run_shows_details_and_github_warning(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "GET" and req["path"] == "/api/v1/submissions/99":
                _send_json(http_h, 200, {
                    "submission": {
                        "id": 99,
                        "user_name": "Ada Lovelace",
                        "content_block_title": "FizzBuzz",
                        "updated_at": "2026-12-18T00:00:00.123456Z",
                        "redo_posts_to_github": True,
                    }
                })
                return
            _send_json(http_h, 404, {"error": "Not found"})

        with _StubServer(handler) as srv:
            # --yes without --base-updated-at must refuse without hitting the API
            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "R", "--yes"],
                stdin_text="Please fix edge cases.",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("--base-updated-at is required with --yes", err)
            self.assertEqual(len(srv.requests), 0)

            # Dry run looks up the submission, shows student/exercise/version, GitHub Redo warning, and exact command
            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "R"],
                stdin_text="Please fix edge cases.",
                api_url=srv.url,
            )
            self.assertEqual(code, 0, err)
            self.assertEqual(len(srv.requests), 1)
            self.assertIn("Ada Lovelace — FizzBuzz", out)
            self.assertIn("2026-12-18T00:00:00.123456Z", out)
            self.assertIn(hafa.REDO_POSTS_TO_GITHUB_WARNING, out)
            self.assertIn(
                "Approved command: hafa submissions grade 99 --grade R --base-updated-at 2026-12-18T00:00:00.123456Z --yes",
                out,
            )

            # Non-Redo dry run does not print the Redo GitHub warning
            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "A"],
                stdin_text="Great job!",
                api_url=srv.url,
            )
            self.assertEqual(code, 0, err)
            self.assertNotIn(hafa.REDO_POSTS_TO_GITHUB_WARNING, out)

    def test_messages_send_and_help_reply_require_keys_with_yes_and_retry_dropped_connections(self) -> None:
        attempts = {"messages": 0, "help": 0}

        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "POST" and req["path"] == "/api/v1/agent/messages":
                attempts["messages"] += 1
                if attempts["messages"] == 1:
                    # Drop the connection without a response -> RemoteDisconnected
                    http_h.connection.close()
                    return
                _send_json(http_h, 201, {
                    "message": {
                        "id": 55,
                        "sent_via_label": "CLI",
                        "body": req["body"]["body"],
                    }
                })
                return
            if req["method"] == "POST" and req["path"] == "/api/v1/help_requests/7/replies":
                attempts["help"] += 1
                # Always drop to verify failure prints client_request_id
                http_h.connection.close()
                return
            _send_json(http_h, 404, {"error": "Not found"})

        with _StubServer(handler) as srv:
            # Missing --idempotency-key with --yes
            code, out, err = self.run_cli(
                ["messages", "send", "--channel", "42", "--yes"],
                stdin_text="Hello class!",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("--idempotency-key is required with --yes", err)
            self.assertEqual(len(srv.requests), 0)

            # Missing --client-request-id with --yes
            code, out, err = self.run_cli(
                ["help", "reply", "7", "--yes"],
                stdin_text="Check line 12.",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("--client-request-id is required with --yes", err)
            self.assertEqual(len(srv.requests), 0)

            # Dropped connection on messages send retries with the exact same Idempotency-Key
            code, out, err = self.run_cli(
                ["messages", "send", "--channel", "42", "--idempotency-key", "hafa-key-0001", "--yes"],
                stdin_text="Hello class!",
                api_url=srv.url,
            )
            self.assertEqual(code, 0, err)
            self.assertEqual(attempts["messages"], 2)
            sent_keys = [r["headers"]["idempotency-key"] for r in srv.requests if r["path"] == "/api/v1/agent/messages"]
            self.assertEqual(sent_keys, ["hafa-key-0001", "hafa-key-0001"])
            self.assertIn("Sent message #55", out)

            # Persistent dropped connection on help reply retries, then prints client_request_id on failure
            code, out, err = self.run_cli(
                ["help", "reply", "7", "--client-request-id", "hafa-req-0001", "--yes"],
                stdin_text="Check line 12.",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(attempts["help"], hafa.MAX_RETRIES + 1)
            self.assertIn("hafa-req-0001", err)
            self.assertIn("re-run with the same --client-request-id", err)

    def test_dry_run_recipient_lookup_and_unverified_fallback(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["path"].startswith("/api/v1/channels/42"):
                _send_json(http_h, 200, {"channel": {"id": 42, "name": "Class Chat", "cohort_name": "Cohort 10"}})
                return
            if req["path"].startswith("/api/v1/direct_conversations/8"):
                _send_json(http_h, 200, {
                    "direct_conversation": {
                        "id": 8,
                        "title": "Ada Lovelace",
                        "cohort_name": "Cohort 10",
                        "users": [{"id": 1, "full_name": "Leon Admin"}, {"id": 2, "full_name": "Ada Lovelace"}],
                    }
                })
                return
            if req["path"].startswith("/api/v1/direct_conversations?student_id=2"):
                _send_json(http_h, 200, {
                    "direct_conversations": [{
                        "id": 8,
                        "cohort_name": "Cohort 10",
                        "users": [{"id": 1, "full_name": "Leon Admin"}, {"id": 2, "full_name": "Ada Lovelace"}],
                    }]
                })
                return
            if req["path"] == "/api/v1/help_requests/7":
                _send_json(http_h, 200, {
                    "help_request": {
                        "id": 7,
                        "status": "open",
                        "cohort_name": "Cohort 10",
                        "context_label": "Ruby Loops",
                        "student": {"id": 2, "full_name": "Ada Lovelace"},
                    }
                })
                return
            _send_json(http_h, 403, {"error": "Missing scope", "code": "forbidden_scope", "scope": "read"})

        with _StubServer(handler) as srv:
            # Channel lookup
            code, out, err = self.run_cli(["messages", "send", "--channel", "42"], stdin_text="Hi!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("#Class Chat", out)
            self.assertIn("cohort: Cohort 10", out)
            self.assertIn("Approved command: hafa messages send --channel 42 --idempotency-key ", out)
            self.assertNotIn("csg_ap_", out)

            # DM lookup
            code, out, err = self.run_cli(["messages", "send", "--dm", "8"], stdin_text="Hi DM!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Leon Admin, Ada Lovelace", out)

            # Recipient lookup
            code, out, err = self.run_cli(["messages", "send", "--recipient", "2"], stdin_text="Hi Ada!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Ada Lovelace", out)

            # Help reply lookup
            code, out, err = self.run_cli(["help", "reply", "7", "--resolve"], stdin_text="Check loop!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Ada Lovelace — Ruby Loops", out)
            self.assertIn("Approved command: hafa help reply 7 --resolve --client-request-id ", out)

            # Lookup failure -> recipient unverified
            code, out, err = self.run_cli(["messages", "send", "--channel", "999"], stdin_text="Hi!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("recipient unverified", out)

            code, out, err = self.run_cli(["help", "reply", "999"], stdin_text="Hi!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("recipient unverified", out)

    def test_submissions_grade_yes_does_not_retry_and_reports_unknown_outcome(self) -> None:
        patch_calls = {"count": 0}

        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "PATCH" and req["path"] == "/api/v1/submissions/99/grade":
                patch_calls["count"] += 1
                http_h.connection.close()
                return
            _send_json(http_h, 404, {"error": "Not found"})

        with _StubServer(handler) as srv:
            code, out, err = self.run_cli(
                [
                    "submissions",
                    "grade",
                    "99",
                    "--grade",
                    "A",
                    "--base-updated-at",
                    "2026-12-18T00:00:00.000000Z",
                    "--yes",
                ],
                stdin_text="Nice!",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(patch_calls["count"], 1)
            self.assertIn("Outcome is unknown", err)
            self.assertIn("hafa submissions show 99", err)

    def test_hafa_new_uses_support_queue_skips_superseded_uses_updated_at_and_warns_on_limit(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["path"] == "/api/v1/channels":
                _send_json(http_h, 200, {"channels": []})
                return
            if req["path"].startswith("/api/v1/direct_conversations"):
                _send_json(http_h, 200, {"direct_conversations": []})
                return
            if req["path"].startswith("/api/v1/support_queue"):
                _send_json(http_h, 200, {
                    "support_queue": {
                        "help_requests": [
                            {
                                "id": 10,
                                "status": "open",
                                "updated_at": "2026-12-18T02:00:00Z",
                                "student": {"full_name": "Ada Lovelace"},
                                "context_label": "Loops",
                                "message": "Still stuck",
                            }
                        ]
                    }
                })
                return
            if req["path"].startswith("/api/v1/submissions"):
                _send_json(http_h, 200, {
                    "meta": {"has_more": True},
                    "submissions": [
                        # Superseded attempt: must be skipped
                        {
                            "id": 1,
                            "latest_submission_id": 2,
                            "user_name": "Ada Lovelace",
                            "content_block_title": "FizzBuzz",
                            "created_at": "2026-12-18T01:00:00Z",
                            "updated_at": "2026-12-18T02:30:00Z",
                            "text": "old attempt",
                        },
                        # Created before --since, edited after --since: must be included
                        {
                            "id": 2,
                            "latest_submission_id": 2,
                            "user_name": "Ada Lovelace",
                            "content_block_title": "FizzBuzz",
                            "created_at": "2026-12-17T00:00:00Z",
                            "updated_at": "2026-12-18T03:00:00Z",
                            "text": "edited attempt",
                        },
                    ],
                })
                return
            _send_json(http_h, 500, {"error": f"Unexpected path {req['path']}"})

        with _StubServer(handler) as srv:
            code, out, err = self.run_cli(["new", "--since", "2026-12-18T01:00:00Z", "--json"], api_url=srv.url)
            self.assertEqual(code, 0, err)
            paths = [r["path"] for r in srv.requests]
            self.assertTrue(any(p.startswith("/api/v1/support_queue") for p in paths))
            self.assertFalse(any(p.startswith("/api/v1/help_requests") for p in paths))

            data = json.loads(out)
            kinds_and_ids = [(item["kind"], item["id"]) for item in data["items"]]
            self.assertEqual(kinds_and_ids, [("submission", 2), ("help_request", 10)])
            self.assertTrue(any("submissions" in w for w in data["warnings"]))

    def test_redirects_are_refused_and_never_followed(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["path"] == "/api/v1/channels":
                _send_json(http_h, 302, {}, headers={"Location": "/leaked"})
                return
            _send_json(http_h, 200, {"leaked": True})

        with _StubServer(handler) as srv:
            code, out, err = self.run_cli(["messages", "list", "--type", "channels"], api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertIn("Refused redirect (HTTP 302)", err)
            self.assertEqual([r["path"] for r in srv.requests], ["/api/v1/channels"])

    def test_http_error_exit_codes(self) -> None:
        cases = [
            (401, {"error": "Unauthorized"}, hafa.EXIT_UNAUTHORIZED, "401 Unauthorized"),
            (403, {"error": "Missing scope", "code": "forbidden_scope", "scope": "grading:write"}, hafa.EXIT_FORBIDDEN, "grading:write"),
            (409, {"error": "Stale", "code": "stale_submission"}, hafa.EXIT_CONFLICT, "stale_submission"),
            (429, {"error": "Too many requests", "retry_after": 60}, hafa.EXIT_RATE_LIMITED, "429 Too Many Requests"),
        ]
        for status, body, expected_exit, expected_text in cases:
            err = hafa.http_error_to_cli_error(status, body, {})
            self.assertEqual(err.exit_code, expected_exit)
            self.assertIn(expected_text, str(err))


if __name__ == "__main__":
    unittest.main()
