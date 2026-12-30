"""Offline public-client tests. No registrations or real OAuth credentials."""
from contextlib import redirect_stderr, redirect_stdout
from io import BytesIO, StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

from tools import register_public as client


ORIGIN = "https://victronink.example.workers.dev"
WANTED = {
    "client_name": "Victronink",
    "redirect_uris": [ORIGIN + "/oauth/callback"],
    "grant_types": ["authorization_code", "refresh_token"],
    "response_types": ["code"],
    "token_endpoint_auth_method": "none",
    "scope": "vrm:read",
}


class PublicRegistrationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "private" / "public.registration.json"
        self.reader = Path(directory.name) / "deployment.lua"
        self.reader.write_text("-- Fresh checkout\nreturn {}\n")
        module = patch.object(client, "DEPLOYMENT_FILE", self.reader)
        module.start()
        self.addCleanup(module.stop)
        self.response = dict(WANTED, client_id="public-id", registration_access_token="mock-private")
        mock = patch.object(client, "build_opener")
        self.addCleanup(mock.stop)
        self.send = mock.start().return_value.open
        self.send.side_effect = self.reply

    def reply(self, request, timeout):
        self.assertEqual(self.path.stat().st_size, 0)
        result = BytesIO(json.dumps(self.response).encode())
        result.code = 201
        return result

    def invoke(self, *options, origin=ORIGIN):
        output = StringIO()
        with redirect_stdout(output), redirect_stderr(output):
            code = client.main(["--origin", origin, "--output", str(self.path), *options])
        self.assertNotIn("mock-private", output.getvalue())
        return code, output.getvalue()

    def test_dry_run_and_bad_origins_do_not_make_requests(self):
        code, output = self.invoke(origin=ORIGIN + "/")
        self.assertEqual(code, 0)
        self.assertIn(WANTED["redirect_uris"][0], output)
        self.assertIn("Dry run", output)
        for bad in ("http://worker.example", "https://example.workers.dev", "https://localhost",
                    "https://127.0.0.1", "https://user@example.org", ORIGIN + "/oauth/callback",
                    ORIGIN + "#mock-private", ORIGIN + "?mock-private", ORIGIN + ":443"):
            self.assertEqual(self.invoke("--apply", origin=bad)[0], 2)
        self.send.assert_not_called()
        self.assertFalse(self.path.parent.exists())

    def test_exact_request_and_offline_id(self):
        self.response["grant_types"] = ["refresh_token", "authorization_code"]
        self.assertEqual(self.invoke("--apply")[0], 0)
        request = self.send.call_args.args[0]
        self.assertEqual(request.full_url, "https://mcp.victronenergy.com/register")
        self.assertEqual(request.get_method(), "POST")
        self.assertEqual(json.loads(request.data), WANTED)
        self.assertFalse(request.has_header("Authorization"))
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.path.parent.stat().st_mode & 0o777, 0o700)
        self.assertEqual(json.loads(self.path.read_text())["response"], self.response)
        self.assertEqual(self.invoke("--show-id"), (0, "public-id\n"))
        self.assertEqual(self.invoke("--show-id", origin="https://other.example.org")[0], 1)
        self.assertEqual(self.invoke("--apply")[0], 2)
        self.send.assert_called_once()
        self.path.chmod(0o644)
        self.assertEqual(self.invoke("--show-id")[0], 2)

    def test_incomplete_or_changed_registration_is_unverified(self):
        for key in [*WANTED, "client_id"]:
            incomplete = self.response.copy()
            del incomplete[key]
            self.assertEqual(client.mismatches(incomplete, WANTED), [key])
        for key, value in [
            ("scope", "vrm:read vrm:write"), ("grant_types", ["authorization_code"]),
            ("redirect_uris", [ORIGIN + "/oauth/callback/"]), ("response_types", ["token"]),
            ("token_endpoint_auth_method", "client_secret_post"), ("client_id", "unsafe\n"),
            ("client_id", "x" * 257), ("client_secret", "mock-private"),
        ]:
            self.assertEqual(client.mismatches({**self.response, key: value}, WANTED), [key])
        self.response["client_secret"] = "mock-private"
        for flag in ("--apply", "--show-id", "--configure-reader"):
            code, output = self.invoke(flag)
            self.assertEqual(code, 1)
            self.assertIn("client_secret", output)
            self.assertNotIn("public-id", output)
        self.send.assert_called_once()
        self.assertEqual(self.reader.read_text(), "-- Fresh checkout\nreturn {}\n")

    def test_offline_reader_configuration_only_writes_verified_public_values(self):
        self.response["client_id"] = r'quote"\123"};error(1)--'
        self.assertEqual(self.invoke("--apply")[0], 0)
        self.send.reset_mock()
        self.assertEqual(self.invoke("--configure-reader", origin=ORIGIN + "/")[0], 0)
        expected = 'return {origin="' + ORIGIN + r'", client_id="quote\"\\123\"};error(1)--"}' + "\n"
        self.assertEqual(self.reader.read_text(), expected)
        before = self.reader.stat().st_ino
        self.assertEqual(self.invoke("--configure-reader")[0], 0)
        self.assertEqual(self.reader.stat().st_ino, before)
        self.assertEqual(self.invoke("--configure-reader", origin="https://other.example.org")[0], 1)
        self.assertEqual(self.reader.read_text(), expected)
        self.send.assert_not_called()

    def test_reader_deployment_conflicts_do_not_overwrite(self):
        self.assertEqual(self.invoke("--apply")[0], 0)
        self.reader.write_text('return {origin="https://other.example.org", client_id="different"}\n')
        original = self.reader.read_text()
        self.assertEqual(self.invoke("--configure-reader")[0], 1)
        self.assertEqual(self.reader.read_text(), original)
        self.reader.unlink()
        self.reader.symlink_to(self.path)
        self.assertEqual(self.invoke("--configure-reader")[0], 1)
        self.assertTrue(self.reader.is_symlink())
        self.send.assert_called_once()

    def test_no_replay_after_uncertain_result(self):
        self.send.side_effect = TimeoutError("mock-private")
        self.assertEqual(self.invoke("--apply")[0], 1)
        self.assertEqual(self.invoke("--apply")[0], 2)
        self.assertEqual(self.path.stat().st_size, 0)
        self.send.assert_called_once()

    def test_redirect_and_bad_callback(self):
        self.assertIsNone(client.NoRedirect().redirect_request(None, None, 307, "", {}, "https://other.example"))
        raw = b'{"error":"invalid_redirect_uri","error_description":"mock-private"}'
        self.send.side_effect = HTTPError(client.ENDPOINT, 400, "", {}, BytesIO(raw))
        code, output = self.invoke("--apply")
        self.assertEqual(code, 1)
        self.assertIn("invalid_redirect_uri", output)
        self.send.assert_called_once()

    def test_refuse_public_directory(self):
        self.path.parent.mkdir()
        self.path.parent.chmod(0o755)
        self.assertEqual(self.invoke("--apply")[0], 2)
        self.send.assert_not_called()
