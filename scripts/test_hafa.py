#!/usr/bin/env python3
"""Unit and local stub-server tests for scripts/hafa and scripts/hafa-wrapper."""

from __future__ import annotations

import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import shlex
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

    @property
    def writes(self) -> list[dict[str, Any]]:
        return [request for request in self.requests if request["method"] != "GET"]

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


def _extract_approved_argv(output: str) -> list[str]:
    for line in output.splitlines():
        if line.startswith("Approved command: "):
            cmd = line.removeprefix("Approved command: ").strip()
            parts = shlex.split(cmd)
            assert parts and parts[0] == "hafa", f"Unexpected approved command: {cmd}"
            return parts[1:]
    raise AssertionError(f"Approved command line not found in output:\n{output}")


def _send_lookup(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
    """Answer the destination lookups the CLI makes before and after approval."""
    path = req["path"].split("?")[0]
    if req["method"] == "GET" and path == "/api/v1/channels/42":
        _send_json(http_h, 200, {"channel": {"id": 42, "name": "Class Chat", "cohort_id": 10, "cohort_name": "Cohort 10", "visibility": "cohort"}})
    elif req["method"] == "GET" and path == "/api/v1/help_requests/7":
        _send_json(http_h, 200, {"help_request": {
            "id": 7, "status": "open", "cohort": {"id": 10, "name": "Cohort 10"},
            "context_label": "Ruby Loops", "student": {"id": 2, "full_name": "Ada Lovelace"},
        }})
    elif req["method"] == "GET" and path == "/api/v1/submissions/99":
        _send_json(http_h, 200, {"submission": {
            "id": 99, "user_name": "Ada Lovelace", "content_block_title": "FizzBuzz", "updated_at": "2026-12-18T00:00:00.000000Z",
        }})
    else:
        _send_json(http_h, 404, {"error": "Not found"})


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

    def preview(self, command: list[str], stdin_text: str, api_url: str) -> list[str]:
        """Run the dry run and return the approved command it prints."""
        code, out, err = self.run_cli(command, stdin_text=stdin_text, api_url=api_url)
        self.assertEqual(code, 0, err)
        return _extract_approved_argv(out)

    def test_wrapper_injects_key_for_help_subcommand(self) -> None:
        bash = shutil.which("bash")
        self.assertIsNotNone(bash, "bash is required to run scripts/hafa-wrapper")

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
                [bash, WRAPPER_PATH, "help", "list"],
                env=base_env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(proc.stdout.strip(), f"KEY={fake_key} ARGS=help list")

            # An empty key file falls back to Keychain
            fake_security = os.path.join(tmp_home, "security")
            open(fake_security, "w", encoding="utf-8").close()
            os.chmod(fake_security, 0o755)
            open(key_path, "w", encoding="utf-8").close()
            for security, code, output in (("echo from-keychain", 0, "KEY=from-keychain ARGS=new"), ("exit 44", 1, "")):
                with open(fake_security, "w", encoding="utf-8") as fh:
                    fh.write(f"#!/bin/sh\n{security}\n")
                proc_empty = subprocess.run(
                    [bash, WRAPPER_PATH, "new"],
                    env={**base_env, "PATH": f"{tmp_home}:{base_env['PATH']}"},
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual((proc_empty.returncode, proc_empty.stdout.strip()), (code, output), proc_empty.stderr)
            self.assertIn("API key not found", proc_empty.stderr)

            # --help and health should still run without injecting a key
            proc_flag = subprocess.run(
                [bash, WRAPPER_PATH, "--help"],
                env=base_env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_flag.returncode, 0, proc_flag.stderr)
            self.assertEqual(proc_flag.stdout.strip(), "KEY= ARGS=--help")

            proc_json_health = subprocess.run(
                [bash, WRAPPER_PATH, "--json", "health"],
                env={**base_env, "PATH": f"{tmp_home}:{base_env['PATH']}"},
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_json_health.stdout.strip(), "KEY= ARGS=--json health", proc_json_health.stderr)

            # Symlinked wrapper without HAFA_BIN resolves sibling scripts/hafa
            link_path = os.path.join(tmp_home, "hafa-link")
            os.symlink(WRAPPER_PATH, link_path)
            proc_link = subprocess.run(
                [bash, link_path, "--help"],
                env={"HOME": tmp_home, "PATH": os.environ.get("PATH", "/usr/bin:/bin")},
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_link.returncode, 0, proc_link.stderr)
            self.assertIn("usage: hafa", proc_link.stdout)

    def test_submissions_grade_requires_base_updated_at_and_sha_and_dry_run_shows_details(self) -> None:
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

            # --yes without --approved-sha256 must refuse without hitting the API
            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "R", "--base-updated-at", "2026-12-18T00:00:00.123456Z", "--yes"],
                stdin_text="Please fix edge cases.",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("--approved-sha256 is required with --yes", err)
            self.assertEqual(len(srv.requests), 0)

            # Dry run looks up the submission, shows student/exercise/version, GitHub Redo warning, hash, and stdin note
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
            self.assertRegex(
                out,
                r"Approved command: hafa submissions grade 99 --grade R --base-updated-at 2026-12-18T00:00:00\.123456Z --approved-sha256 [0-9a-f]{64} --yes",
            )
            self.assertIn("pipe the exact same text into stdin", out)

            # Non-Redo dry run does not print the Redo GitHub warning
            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "A"],
                stdin_text="Great job!",
                api_url=srv.url,
            )
            self.assertEqual(code, 0, err)
            self.assertNotIn(hafa.REDO_POSTS_TO_GITHUB_WARNING, out)

    def test_approved_sha256_enforcement_for_messages_help_and_grades(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "GET" and req["path"].startswith("/api/v1/channels/42"):
                _send_json(http_h, 200, {"channel": {"id": 42, "name": "Class Chat", "cohort_name": "Cohort 10"}})
                return
            if req["method"] == "POST" and req["path"] == "/api/v1/agent/messages":
                _send_json(http_h, 201, {"message": {"id": 55, "sent_via_label": "CLI", "body": req["body"]["body"]}})
                return
            if req["method"] == "GET" and req["path"] == "/api/v1/help_requests/7":
                _send_json(http_h, 200, {
                    "help_request": {
                        "id": 7,
                        "status": "open",
                        "cohort": {"id": 10, "name": "Cohort 10"},
                        "context_label": "Ruby Loops",
                        "student": {"id": 2, "full_name": "Ada Lovelace"},
                    }
                })
                return
            if req["method"] == "POST" and req["path"] == "/api/v1/help_requests/7/replies":
                # Short write-only response shape
                _send_json(http_h, 201, {
                    "help_request": {"id": 7, "status": "resolved", "updated_at": "2026-12-18T00:01:00Z"},
                    "reply": {"id": 88},
                    "replayed": False,
                })
                return
            if req["method"] == "GET" and req["path"] == "/api/v1/submissions/99":
                _send_json(http_h, 200, {
                    "submission": {
                        "id": 99,
                        "user_name": "Ada Lovelace",
                        "content_block_title": "FizzBuzz",
                        "updated_at": "2026-12-18T00:00:00.123456Z",
                    }
                })
                return
            if req["method"] == "PATCH" and req["path"] == "/api/v1/submissions/99/grade":
                # Short write-only response shape
                _send_json(http_h, 200, {
                    "submission": {
                        "id": 99,
                        "grade": req["body"]["grade"],
                        "updated_at": "2026-12-18T00:02:00.000000Z",
                    }
                })
                return
            _send_json(http_h, 404, {"error": "Not found"})

        with _StubServer(handler) as srv, tempfile.TemporaryDirectory() as tmpdir:
            # --- 1. Messages send (stdin + file) ---
            code, out, err = self.run_cli(["messages", "send", "--channel", "42"], stdin_text="Original message", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("pipe the exact same text into stdin", out)
            msg_argv = _extract_approved_argv(out)
            srv.requests.clear()

            # Missing stdin refused without sending
            code, _, err = self.run_cli(msg_argv, stdin_text="", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Changed stdin refused without sending
            code, _, err = self.run_cli(msg_argv, stdin_text="Tampered message", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("changed since preview", err)
            self.assertEqual(len(srv.writes), 0)

            # Changed target flag refused without sending
            tampered_target = [a if a != "42" else "43" for a in msg_argv]
            code, _, err = self.run_cli(tampered_target, stdin_text="Original message", api_url=srv.url)
            self.assertNotEqual(code, 0)
            self.assertEqual(len(srv.writes), 0)

            # Unchanged stdin succeeds
            code, out, err = self.run_cli(msg_argv, stdin_text="Original message", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Sent message #55", out)
            self.assertEqual(len(srv.writes), 1)
            srv.requests.clear()

            # Relative --file prints absolute path and detects file edits even from another cwd
            body_file = os.path.join(tmpdir, "msg.txt")
            with open(body_file, "w", encoding="utf-8") as fh:
                fh.write("File message body")
            old_cwd = os.getcwd()
            try:
                os.chdir(tmpdir)
                code, out, err = self.run_cli(["messages", "send", "--channel", "42", "--file", "msg.txt"], api_url=srv.url)
                self.assertEqual(code, 0, err)
                self.assertNotIn("pipe the exact same text into stdin", out)
                file_msg_argv = _extract_approved_argv(out)
                self.assertIn(os.path.realpath(body_file), [os.path.realpath(part) for part in file_msg_argv])
                srv.requests.clear()

                # Run from a different folder -> still resolves absolute path and succeeds
                other_dir = os.path.join(tmpdir, "other")
                os.makedirs(other_dir)
                os.chdir(other_dir)
                code, out, err = self.run_cli(file_msg_argv, api_url=srv.url)
                self.assertEqual(code, 0, err)
                self.assertEqual(len(srv.writes), 1)
                srv.requests.clear()

                # Edit file -> refused without sending
                with open(body_file, "w", encoding="utf-8") as fh:
                    fh.write("Edited message body")
                code, _, err = self.run_cli(file_msg_argv, api_url=srv.url)
                self.assertEqual(code, hafa.EXIT_USAGE)
                self.assertIn("changed since preview", err)
                self.assertEqual(len(srv.writes), 0)
            finally:
                os.chdir(old_cwd)

            # --- 2. Help reply (stdin + file + flag change) ---
            code, out, err = self.run_cli(["help", "reply", "7", "--resolve"], stdin_text="Check your loop.", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("pipe the exact same text into stdin", out)
            help_argv = _extract_approved_argv(out)
            srv.requests.clear()

            # Missing stdin refused
            code, _, _ = self.run_cli(help_argv, stdin_text="", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Changed stdin refused
            code, _, _ = self.run_cli(help_argv, stdin_text="Different reply.", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Dropped --resolve flag refused
            without_resolve = [a for a in help_argv if a != "--resolve"]
            code, _, _ = self.run_cli(without_resolve, stdin_text="Check your loop.", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Unchanged send succeeds (including short write-only response)
            code, out, err = self.run_cli(help_argv, stdin_text="Check your loop.", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Posted reply #88 on help request #7 [resolved]", out)
            self.assertEqual(len(srv.writes), 1)
            srv.requests.clear()

            # Help reply with edited --file refused
            reply_file = os.path.join(tmpdir, "reply.txt")
            with open(reply_file, "w", encoding="utf-8") as fh:
                fh.write("Initial reply")
            code, out, err = self.run_cli(["help", "reply", "7", "--file", reply_file], api_url=srv.url)
            self.assertEqual(code, 0, err)
            reply_file_argv = _extract_approved_argv(out)
            srv.requests.clear()
            with open(reply_file, "w", encoding="utf-8") as fh:
                fh.write("Edited reply")
            code, _, _ = self.run_cli(reply_file_argv, api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # --- 3. Submissions grade (stdin, feedback file, rubric file, flag change, short response) ---
            code, out, err = self.run_cli(["submissions", "grade", "99", "--grade", "A"], stdin_text="Clean code!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            grade_stdin_argv = _extract_approved_argv(out)
            srv.requests.clear()

            # Missing stdin must refuse (never save empty feedback!)
            code, _, err = self.run_cli(grade_stdin_argv, stdin_text="", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("changed since preview", err)
            self.assertEqual(len(srv.writes), 0)

            # Changed stdin refused
            code, _, _ = self.run_cli(grade_stdin_argv, stdin_text="Changed feedback!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Changed --grade flag refused
            changed_grade_argv = [a if a != "A" else "B" for a in grade_stdin_argv]
            code, _, _ = self.run_cli(changed_grade_argv, stdin_text="Clean code!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Unchanged stdin grade succeeds and formats short write-only response cleanly
            code, out, err = self.run_cli(grade_stdin_argv, stdin_text="Clean code!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertEqual(out.strip(), "Graded submission #99: A")
            self.assertEqual(len(srv.writes), 1)
            srv.requests.clear()

            # Grade with --file and --rubric-file: detects edit to either file
            fb_file = os.path.join(tmpdir, "feedback.txt")
            rubric_file = os.path.join(tmpdir, "rubric.json")
            with open(fb_file, "w", encoding="utf-8") as fh:
                fh.write("Solid work")
            with open(rubric_file, "w", encoding="utf-8") as fh:
                json.dump([{"rubric_criterion_id": 1, "rating": "meets", "feedback": "Clear"}], fh)

            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "A", "--file", fb_file, "--rubric-file", rubric_file],
                api_url=srv.url,
            )
            self.assertEqual(code, 0, err)
            grade_files_argv = _extract_approved_argv(out)
            self.assertIn(os.path.abspath(fb_file), grade_files_argv)
            self.assertIn(os.path.abspath(rubric_file), grade_files_argv)
            srv.requests.clear()

            # Edit rubric file -> refused without sending
            with open(rubric_file, "w", encoding="utf-8") as fh:
                json.dump([{"rubric_criterion_id": 1, "rating": "exceeds", "feedback": "Changed"}], fh)
            code, _, _ = self.run_cli(grade_files_argv, api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Restore rubric file, edit feedback file -> refused without sending
            with open(rubric_file, "w", encoding="utf-8") as fh:
                json.dump([{"rubric_criterion_id": 1, "rating": "meets", "feedback": "Clear"}], fh)
            with open(fb_file, "w", encoding="utf-8") as fh:
                fh.write("Tampered feedback")
            code, _, _ = self.run_cli(grade_files_argv, api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertEqual(len(srv.writes), 0)

            # Restore feedback file -> succeeds
            with open(fb_file, "w", encoding="utf-8") as fh:
                fh.write("Solid work")
            code, out, err = self.run_cli(grade_files_argv, api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertEqual(len(srv.writes), 1)

    def test_messages_send_and_help_reply_require_keys_with_yes_and_retry_dropped_connections(self) -> None:
        attempts = {"messages": 0, "help": 0}

        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "POST" and req["path"] == "/api/v1/agent/messages":
                attempts["messages"] += 1
                if attempts["messages"] == 1:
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
                http_h.connection.close()
                return
            _send_lookup(req, http_h)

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
                self.preview(["messages", "send", "--channel", "42", "--idempotency-key", "hafa-key-0001"], "Hello class!", srv.url),
                stdin_text="Hello class!",
                api_url=srv.url,
            )
            self.assertEqual(code, 0, err)
            self.assertEqual(attempts["messages"], 2)
            sent_keys = [r["headers"]["idempotency-key"] for r in srv.requests if r["path"] == "/api/v1/agent/messages"]
            self.assertEqual(sent_keys, ["hafa-key-0001", "hafa-key-0001"])
            self.assertIn("Sent message #55", out)

            # Persistent dropped connection on help reply retries, then prints client_request_id on failure
            approved = self.preview(["help", "reply", "7"], "Check line 12.", srv.url)
            request_id = approved[approved.index("--client-request-id") + 1]
            code, out, err = self.run_cli(
                approved,
                stdin_text="Check line 12.",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(attempts["help"], hafa.MAX_RETRIES + 1)
            self.assertIn(request_id, err)
            self.assertIn("re-run with the same --client-request-id", err)

    def test_non_json_200_and_truncated_error_body_treated_as_network_errors(self) -> None:
        counts = {"non_json": 0, "truncated": 0}

        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["path"] == "/api/v1/agent/messages":
                counts["non_json"] += 1
                raw = b"<html>upstream proxy error</html>"
                http_h.send_response(200)
                http_h.send_header("Content-Type", "text/html")
                http_h.send_header("Content-Length", str(len(raw)))
                http_h.end_headers()
                http_h.wfile.write(raw)
                return
            if req["path"] == "/api/v1/help_requests/7/replies":
                counts["truncated"] += 1
                http_h.send_response(502)
                http_h.send_header("Content-Type", "application/json")
                http_h.send_header("Content-Length", "200")
                http_h.end_headers()
                http_h.wfile.write(b'{"error":"partial')
                http_h.wfile.flush()
                http_h.connection.close()
                return
            if req["path"] == "/api/v1/submissions/99/grade":
                raw = b"<html>gateway</html>"
                http_h.send_response(200)
                http_h.send_header("Content-Type", "text/html")
                http_h.send_header("Content-Length", str(len(raw)))
                http_h.end_headers()
                http_h.wfile.write(raw)
                return
            _send_lookup(req, http_h)

        with _StubServer(handler) as srv:
            code, _, err = self.run_cli(
                self.preview(["messages", "send", "--channel", "42", "--idempotency-key", "hafa-nonjson-01"], "Hi", srv.url),
                stdin_text="Hi",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(counts["non_json"], hafa.MAX_RETRIES + 1)
            self.assertIn("hafa-nonjson-01", err)
            self.assertIn("re-run with the same --idempotency-key", err)

            approved = self.preview(["help", "reply", "7"], "Hi", srv.url)
            request_id = approved[approved.index("--client-request-id") + 1]
            code, _, err = self.run_cli(
                approved,
                stdin_text="Hi",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(counts["truncated"], hafa.MAX_RETRIES + 1)
            self.assertIn(request_id, err)
            self.assertIn("re-run with the same --client-request-id", err)

            code, _, err = self.run_cli(
                self.preview(["submissions", "grade", "99", "--grade", "A", "--base-updated-at", "2026-12-18T00:00:00.000000Z"], "Nice!", srv.url),
                stdin_text="Nice!",
                api_url=srv.url,
            )
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertIn("Outcome is unknown", err)
            self.assertIn("hafa submissions show 99", err)

    def test_dry_run_recipient_lookup_group_dm_exclusion_and_real_help_request_shape(self) -> None:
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
                # Group DM first (3 users, must be ignored), then two 1:1 DMs in different workspaces
                _send_json(http_h, 200, {
                    "direct_conversations": [
                        {
                            "id": 99,
                            "workspace_id": 10,
                            "cohort_name": "Cohort 10",
                            "users": [
                                {"id": 1, "full_name": "Leon Admin"},
                                {"id": 2, "full_name": "Ada Lovelace"},
                                {"id": 3, "full_name": "Grace Hopper"},
                            ],
                        },
                        {
                            "id": 8,
                            "workspace_id": 10,
                            "cohort_name": "Cohort 10",
                            "users": [{"id": 1, "full_name": "Leon Admin"}, {"id": 2, "full_name": "Ada Lovelace"}],
                        },
                    ]
                })
                return
            if req["path"].startswith("/api/v1/direct_conversations?student_id=3"):
                # Only a 3-user group DM exists -> must NOT match as 1:1 recipient
                _send_json(http_h, 200, {
                    "direct_conversations": [
                        {
                            "id": 99,
                            "workspace_id": 10,
                            "cohort_name": "Cohort 10",
                            "users": [
                                {"id": 1, "full_name": "Leon Admin"},
                                {"id": 2, "full_name": "Ada Lovelace"},
                                {"id": 3, "full_name": "Grace Hopper"},
                            ],
                        }
                    ]
                })
                return
            if req["path"] == "/api/v1/help_requests/7":
                # Real HelpRequestSerializer shape: cohort is {id, name}
                _send_json(http_h, 200, {
                    "help_request": {
                        "id": 7,
                        "status": "open",
                        "cohort": {"id": 10, "name": "Cohort 10"},
                        "context_label": "Ruby Loops",
                        "student": {"id": 2, "full_name": "Ada Lovelace", "email": "ada@example.com"},
                    }
                })
                return
            if req["path"].startswith("/api/v1/support_queue"):
                _send_json(http_h, 200, {
                    "support_queue": {
                        "help_requests": [{
                            "id": 7,
                            "status": "open",
                            "cohort": {"id": 10, "name": "Cohort 10"},
                            "context_label": "Ruby Loops",
                            "message": "Stuck on loops",
                            "student": {"id": 2, "full_name": "Ada Lovelace", "email": "ada@example.com"},
                        }]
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
            self.assertIn("--approved-sha256 ", out)
            self.assertNotIn("csg_ap_", out)

            # DM lookup
            code, out, err = self.run_cli(["messages", "send", "--dm", "8"], stdin_text="Hi DM!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Leon Admin, Ada Lovelace", out)

            # Recipient lookup skips 3-user group DM #99 and matches 2-user DM #8
            code, out, err = self.run_cli(["messages", "send", "--recipient", "2"], stdin_text="Hi Ada!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("recipient user #2, DM #8 (Leon Admin, Ada Lovelace", out)
            self.assertNotIn("DM #99", out)

            # Recipient with only a 3-user group DM has no approved command
            code, out, err = self.run_cli(["messages", "send", "--recipient", "3"], stdin_text="Hi Grace!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(out, "")
            self.assertIn("no 1:1 conversation", err)

            # Help reply lookup reads real cohort.{id, name}
            code, out, err = self.run_cli(["help", "reply", "7", "--resolve"], stdin_text="Check loop!", api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Ada Lovelace — Ruby Loops, cohort: Cohort 10, status: open", out)
            self.assertIn("Approved command: hafa help reply 7 --resolve --client-request-id ", out)

            # Support queue list reads real student.full_name
            code, out, err = self.run_cli(["help", "list", "--queue"], api_url=srv.url)
            self.assertEqual(code, 0, err)
            self.assertIn("Ada Lovelace (Ruby Loops)", out)

            # Lookup failure -> no approved command
            code, out, err = self.run_cli(["messages", "send", "--channel", "999"], stdin_text="Hi!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_FORBIDDEN)
            self.assertEqual(out, "")
            self.assertIn("nothing was sent", err)

            code, out, err = self.run_cli(["help", "reply", "999"], stdin_text="Hi!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_FORBIDDEN)
            self.assertEqual(out, "")
            self.assertIn("nothing was sent", err)

    def test_submissions_grade_yes_does_not_retry_and_reports_unknown_outcome_on_network_and_5xx(self) -> None:
        patch_calls = {"count": 0}
        mode: dict[str, Any] = {"response": "drop"}

        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "PATCH" and req["path"] == "/api/v1/submissions/99/grade":
                patch_calls["count"] += 1
                if mode["response"] == "drop":
                    http_h.connection.close()
                elif mode["response"] == "503":
                    _send_json(http_h, 503, {"error": "Service unavailable"})
                else:
                    _send_json(http_h, 200, mode["response"])
                return
            _send_lookup(req, http_h)

        with _StubServer(handler) as srv:
            grade_argv = self.preview(["submissions", "grade", "99", "--grade", "A"], "Nice!", srv.url)

            # Dropped connection
            code, _, err = self.run_cli(grade_argv, stdin_text="Nice!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(patch_calls["count"], 1)
            self.assertIn("Outcome is unknown", err)
            self.assertIn("hafa submissions show 99", err)

            # 5xx response
            patch_calls["count"] = 0
            mode["response"] = "503"
            code, _, err = self.run_cli(grade_argv, stdin_text="Nice!", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_ERROR)
            self.assertEqual(patch_calls["count"], 1)
            self.assertIn("Outcome is unknown", err)
            self.assertIn("hafa submissions show 99", err)

            # A 200 without the saved submission is not a success
            for response in (None, [], {}, {"submission": None}, {"submission": {}}):
                with self.subTest(response=response):
                    patch_calls["count"] = 0
                    mode["response"] = response
                    code, out, err = self.run_cli(grade_argv, stdin_text="Nice!", api_url=srv.url)
                    self.assertEqual(code, hafa.EXIT_ERROR)
                    self.assertEqual(out, "")
                    self.assertEqual(patch_calls["count"], 1)
                    self.assertIn("Outcome is unknown", err)

    def test_approved_command_is_refused_when_its_surroundings_change(self) -> None:
        changes: dict[str, Any] = {}

        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            path = req["path"].split("?")[0]
            if req["method"] != "GET":
                _send_json(http_h, 200, {"message": {"id": 1}, "reply": {"id": 1}, "submission": {"id": 99}})
            elif path == "/api/v1/channels/42" and "visibility" in changes:
                _send_json(http_h, 200, {"channel": {"id": 42, "name": "Class Chat", "cohort_id": 10, "cohort_name": "Cohort 10", "visibility": changes["visibility"],
                    "learners_can_access": changes.get("learners_can_access", False)}})
            elif path == "/api/v1/direct_conversations":
                _send_json(http_h, 200, {"direct_conversations": [{
                    "id": changes.get("dm_id", 8), "users": [{"id": 1, "full_name": "Leon"}, {"id": 2, "full_name": "Ada"}],
                }]})
            elif path == "/api/v1/submissions/99":
                _send_json(http_h, 200, {"submission": {
                    "id": 99, "user_name": "Ada", "content_block_title": "FizzBuzz", "updated_at": "2026-12-18T00:00:00Z",
                    "redo_posts_to_github": changes.get("redo_posts_to_github", False),
                    "redo_github_destination": changes.get("redo_github_destination"),
                }})
            else:
                _send_lookup(req, http_h)

        channel = ["messages", "send", "--channel", "42"]
        redo = ["submissions", "grade", "99", "--grade", "R"]
        with _StubServer(handler) as srv, _StubServer(handler) as other:
            for command in (channel, ["messages", "send", "--recipient", "2"], ["help", "reply", "7"], redo):
                with self.subTest(command=command):
                    approved = self.preview(command, "Hi", srv.url)
                    srv.requests.clear()
                    # Another server
                    code, _, err = self.run_cli(approved, stdin_text="Hi", api_url=other.url)
                    self.assertEqual(code, hafa.EXIT_USAGE)
                    self.assertIn("server", err)
                    self.assertEqual(other.writes, [])
                    # Another key: the server de-duplicates per key
                    with mock.patch.dict(os.environ, {"HAFA_API_KEY": "csg_ap_" + "b" * 64}):
                        code, _, _ = self.run_cli(approved, stdin_text="Hi", api_url=srv.url)
                    self.assertEqual(code, hafa.EXIT_USAGE)
                    self.assertEqual(srv.writes, [])
                    # Nothing changed
                    code, _, err = self.run_cli(approved, stdin_text="Hi", api_url=srv.url)
                    self.assertEqual(code, 0, err)
                    self.assertEqual(len(srv.writes), 1)

            # The approved conversation is posted to by ID
            srv.requests.clear()
            approved = self.preview(["messages", "send", "--recipient", "2"], "Hi", srv.url)
            self.run_cli(approved, stdin_text="Hi", api_url=srv.url)
            self.assertEqual(srv.writes[0]["body"], {"body": "Hi", "direct_conversation_id": 8})

            for command, before, change in (
                (channel, {}, {"visibility": "public"}),
                (channel, {"visibility": "cohort"}, {"learners_can_access": True}),
                (["messages", "send", "--recipient", "2"], {}, {"dm_id": 12}),
                (redo, {}, {"redo_posts_to_github": True}),
                (redo, {"redo_posts_to_github": True, "redo_github_destination": "ada/one"}, {"redo_github_destination": "ada/two"}),
            ):
                with self.subTest(change=change):
                    changes.clear()
                    changes.update(before)
                    approved = self.preview(command, "Hi", srv.url)
                    srv.requests.clear()
                    changes.update(change)
                    code, _, err = self.run_cli(approved, stdin_text="Hi", api_url=srv.url)
                    self.assertEqual(code, hafa.EXIT_USAGE)
                    self.assertIn("changed since preview", err)
                    self.assertEqual(srv.writes, [])

    def test_passing_grade_without_feedback_still_warns_about_github(self) -> None:
        with _StubServer(_send_lookup) as srv:
            code, out, err = self.run_cli(["submissions", "grade", "99", "--grade", "A"], stdin_text="", api_url=srv.url)
        self.assertEqual(code, 0, err)
        self.assertIn(hafa.PASS_CLOSES_GITHUB_ISSUE_NOTE, out)

    def test_text_output_is_safe_and_complete(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            path = req["path"].split("?")[0]
            if path == "/api/v1/grading_queue":
                _send_json(http_h, 200, {"submissions": [], "counts": {}, "meta": {"page": 2, "has_next_page": True}})
            elif path == "/api/v1/submissions/5":
                _send_json(http_h, 200, {"submission": {
                    "id": 5, "user_name": "Ada", "content_block_title": "FizzBuzz", "updated_at": "2026-12-18T00:00:00Z",
                    "text": "line 1\n\x1b[2Jline 2", "rubric": {"title": "R", "criteria": [{"id": 1, "title": "Runs"}]},
                }})
            else:
                _send_lookup(req, http_h)

        with _StubServer(handler) as srv:
            _, out, _ = self.run_cli(["submissions", "show", "5"], api_url=srv.url)
            self.assertIn("line 1\n\\x1b[2Jline 2", out)
            for argv in (["--json", "submissions", "show", "5"], ["submissions", "show", "5", "--json"]):
                _, out, _ = self.run_cli(argv, api_url=srv.url)
                self.assertEqual(json.loads(out)["submission"]["text"], "line 1\n\x1b[2Jline 2")

            _, out, _ = self.run_cli(["submissions", "list", "--queue", "--page", "2"], api_url=srv.url)
            self.assertIn("page=2", srv.requests[-1]["path"])
            self.assertIn("add --page 3", out)

            _, out, _ = self.run_cli(["submissions", "grade", "5", "--grade", "A"], stdin_text="Hi", api_url=srv.url)
            self.assertIn("no ratings were given", out)

            # A reused ID would return the earlier reply as if the new text had been posted.
            code, _, err = self.run_cli(["help", "reply", "7", "--client-request-id", "hafa-old-0001"], stdin_text="New", api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("only goes with --yes", err)

    def test_key_is_not_sent_over_plain_http(self) -> None:
        with mock.patch.object(hafa, "_HTTP_OPENER") as opener:
            code, _, err = self.run_cli(["new"], api_url="http://example.com")
        self.assertEqual(code, hafa.EXIT_USAGE)
        self.assertIn("must use https", err)
        opener.open.assert_not_called()

    def test_send_without_saved_record_is_not_reported_as_sent(self) -> None:
        def handler(req: dict[str, Any], http_h: http.server.BaseHTTPRequestHandler) -> None:
            if req["method"] == "GET":
                _send_lookup(req, http_h)
            else:
                _send_json(http_h, 200, {})

        with _StubServer(handler) as srv:
            for command, key in ((["messages", "send", "--channel", "42"], "--idempotency-key"), (["help", "reply", "7"], "--client-request-id")):
                with self.subTest(command=command):
                    approved = self.preview(command, "Hi", srv.url)
                    srv.requests.clear()
                    code, out, err = self.run_cli(approved, stdin_text="Hi", api_url=srv.url)
                    self.assertEqual(code, hafa.EXIT_ERROR)
                    self.assertEqual(out, "")
                    self.assertIn(f"re-run with the same {key}", err)
                    self.assertEqual(len(srv.writes), hafa.MAX_RETRIES + 1)

    def test_unusable_input_files_are_refused(self) -> None:
        base = ["submissions", "grade", "99", "--grade", "A", "--base-updated-at", "2026-12-18T00:00:00Z"]
        submission = {"submission": {"id": 99, "updated_at": "2026-12-18T00:00:00Z"}}
        with tempfile.TemporaryDirectory() as tmpdir, _StubServer(lambda _req, http_h: _send_json(http_h, 200, submission)) as srv:
            path = os.path.join(tmpdir, "input")
            for content, expected in (
                (b'[{"rubric_criterion_id": 1, "rating": "met", "comment": "lost"}]', "unknown keys: comment"),
                (b'{"rubric_criterion_id": 1}', "JSON array"),
                (b'[{"rubric_criterion_id": 1, "rating": "met", "feedback": ["lost"]}]', "text for rating and feedback"),
                (b'[{"rubric_criterion_id": 1, "rating": "met", "feedback": 0}]', "text for rating and feedback"),
                (b'[{"rubric_criterion_id": "1", "rating": "met"}]', "number for rubric_criterion_id"),
                (b"\xff\xfe", "Could not read"),
            ):
                with self.subTest(content=content):
                    with open(path, "wb") as fh:
                        fh.write(content)
                    code, _, err = self.run_cli([*base, "--rubric-file", path], api_url=srv.url)
                    self.assertEqual(code, hafa.EXIT_USAGE)
                    self.assertIn(expected, err)

            code, _, err = self.run_cli(["messages", "send", "--channel", "5", "--file", path], api_url=srv.url)
            self.assertEqual(code, hafa.EXIT_USAGE)
            self.assertIn("Could not read --file", err)

    def test_wrapper_copied_as_hafa_without_the_cli_stops(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_home:
            copied = os.path.join(tmp_home, "hafa")
            shutil.copy(WRAPPER_PATH, copied)
            proc = subprocess.run(
                [copied, "--help"],
                env={"HOME": tmp_home, "PATH": os.environ.get("PATH", "/usr/bin:/bin")},
                capture_output=True, text=True, check=False, timeout=10,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("Hafa Class CLI not found", proc.stderr)

            # HAFA_BIN as a bare name that resolves back to the wrapper on PATH
            proc = subprocess.run(
                [copied, "--help"],
                env={"HOME": tmp_home, "HAFA_BIN": "hafa", "PATH": f"{tmp_home}:/usr/bin:/bin"},
                cwd="/", capture_output=True, text=True, check=False, timeout=10,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("Hafa Class CLI not found", proc.stderr)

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
                                "cohort": {"id": 10, "name": "Cohort 10"},
                                "updated_at": "2026-12-18T02:00:00Z",
                                "student": {"id": 2, "full_name": "Ada Lovelace", "email": "ada@example.com"},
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
                        {
                            "id": 1,
                            "latest_submission_id": 2,
                            "user_name": "Ada Lovelace",
                            "content_block_title": "FizzBuzz",
                            "created_at": "2026-12-18T01:00:00Z",
                            "updated_at": "2026-12-18T02:30:00Z",
                            "text": "old attempt",
                        },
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
            hr_item = next(i for i in data["items"] if i["kind"] == "help_request")
            self.assertEqual(hr_item["cohort_id"], 10)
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
