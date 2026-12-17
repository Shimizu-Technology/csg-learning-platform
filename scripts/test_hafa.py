#!/usr/bin/env python3
"""Unit tests for scripts/hafa CLI (stdlib unittest, no network)."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

HAFA_PATH = os.path.join(os.path.dirname(__file__), "hafa")
loader = importlib.machinery.SourceFileLoader("hafa_cli", HAFA_PATH)
spec = importlib.util.spec_from_loader("hafa_cli", loader)
hafa = importlib.util.module_from_spec(spec)
loader.exec_module(hafa)


class HafaCliTest(unittest.TestCase):
    def setUp(self) -> None:
        self.env_patch = mock.patch.dict(
            os.environ,
            {"HAFA_API_KEY": "csg_ap_" + "a" * 64, "HAFA_API_URL": "http://127.0.0.1:3999"},
            clear=False,
        )
        self.env_patch.start()

    def tearDown(self) -> None:
        self.env_patch.stop()

    def run_cli(self, argv: list[str], stdin_text: str = "") -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdin", io.StringIO(stdin_text)):
            with redirect_stdout(out), redirect_stderr(err):
                code = hafa.main(argv)
        return code, out.getvalue(), err.getvalue()

    def test_dry_run_messages_send_makes_no_http_request_and_never_prints_key(self) -> None:
        with mock.patch.object(hafa, "request_json") as req:
            code, out, err = self.run_cli(["messages", "send", "--channel", "42", "--json"], stdin_text="Hello class!")
        self.assertEqual(code, 0, err)
        req.assert_not_called()
        payload = json.loads(out)
        self.assertTrue(payload["dry_run"])
        self.assertEqual(payload["payload"]["channel_id"], 42)
        self.assertEqual(payload["payload"]["body"], "Hello class!")
        self.assertNotIn("csg_ap_", out)

    def test_dry_run_help_reply_from_file_makes_no_http_request(self) -> None:
        with tempfile.NamedTemporaryFile("w", delete=False) as tmp:
            tmp.write("Check line 12 of your loop.")
            path = tmp.name
        try:
            with mock.patch.object(hafa, "request_json") as req:
                code, out, err = self.run_cli(["help", "reply", "7", "--resolve", "--file", path])
            self.assertEqual(code, 0, err)
            req.assert_not_called()
            self.assertIn("DRY RUN (not sent)", out)
            self.assertIn("reply & resolve on help request #7", out)
            self.assertIn("Check line 12 of your loop.", out)
        finally:
            os.unlink(path)

    def test_dry_run_submissions_grade_with_base_updated_at_makes_no_http_request(self) -> None:
        with mock.patch.object(hafa, "request_json") as req:
            code, out, err = self.run_cli(
                ["submissions", "grade", "99", "--grade", "R", "--base-updated-at", "2026-12-18T00:00:00.000000Z"],
                stdin_text="Please add edge case handling.",
            )
        self.assertEqual(code, 0, err)
        req.assert_not_called()
        self.assertIn("DRY RUN (not sent)", out)
        self.assertIn("submission #99 as R", out)
        self.assertIn("Please add edge case handling.", out)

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
