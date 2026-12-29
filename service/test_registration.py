"""Exercise the SDK registration client through an offline HTTP transport."""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

from cryptography.fernet import Fernet
import httpx2

from main import create_app
from provider import ISSUER
from register import load_registration, main, public_origin, register

ORIGIN = "https://energy.example"


class RegistrationTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.path = Path(root.name) / "energy.registration.json"
        self.sent = []
        self.reply = {"client_id":"test-id","client_secret":"mock-only", "scope":"vrm:read"}

    def factory(self):
        def respond(request):
            self.sent.append(request)
            return httpx2.Response(201, json=self.reply)
        return httpx2.AsyncClient(transport=httpx2.MockTransport(respond))

    async def test_once_and_startup(self):
        await register(ORIGIN, self.path, http_factory=self.factory)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(load_registration(self.path, ORIGIN)[:2], ("test-id","mock-only"))
        with self.assertRaises(FileExistsError):
            await register(ORIGIN, self.path, http_factory=self.factory)
        self.assertEqual(len(self.sent), 1)
        request = self.sent[0]
        self.assertEqual((request.method,str(request.url)), ("POST", ISSUER+"/register"))
        body = json.loads(request.content)
        self.assertEqual(body["redirect_uris"], [ORIGIN+"/oauth/callback"])
        self.assertEqual(body["scope"], "vrm:read")
        self.assertEqual(body["grant_types"], ["authorization_code","refresh_token"])
        self.assertEqual(body["application_type"], "web")
        env = {"ENERGY_MODE":"victron", "ENERGY_ORIGIN":ORIGIN, "ENERGY_DB":":memory:",
               "ENERGY_KEY":Fernet.generate_key().decode(), "VRM_REGISTRATION_FILE":str(self.path)}
        with patch.dict(os.environ, env, clear=True):
            app = create_app()
            async with app.router.lifespan_context(app):
                self.assertEqual(app.title, "FastAPI")
            os.environ["VRM_CLIENT_ID"] = "conflict"
            with self.assertRaises(RuntimeError):
                create_app()

    async def test_unsafe_response_or_redirect(self):
        for index, changes in enumerate((
            {"scope":"vrm:read vrm:write"}, {"redirect_uris":["https://different.example"]},
            {"client_secret_expires_at":time.time()-1},
        )):
            with patch.dict(self.reply, changes):
                path = self.path.with_suffix(f".{index}")
                with self.assertRaises(ValueError):
                    await register(ORIGIN, path, http_factory=self.factory)
                self.assertEqual(path.stat().st_size, 0)

    async def test_registration_reuse_limits(self):
        self.reply["client_secret_expires_at"] = time.time()+3600
        await register(ORIGIN, self.path, http_factory=self.factory)
        with self.assertRaises(ValueError):
            load_registration(self.path, "https://different.example")
        with patch("register.time.time", return_value=time.time()+7200):
            with self.assertRaises(ValueError):
                load_registration(self.path, ORIGIN)
        self.path.chmod(0o644)
        with self.assertRaises(ValueError):
            load_registration(self.path, ORIGIN)

    async def test_unsafe_origins(self):
        for origin in ("https://localhost", "https://127.0.0.1", "https://host.example/path",
                       "https://person@host.example", "https://host.example?port", "http://host.example"):
            with self.assertRaises(ValueError):
                public_origin(origin)

    def test_operator_dry_run(self):
        output = StringIO()
        args = ["register.py", "--origin", ORIGIN, "--output", str(self.path)]
        with patch("sys.argv", args), patch("register.logging.disable"), patch("register.register") as call:
            with redirect_stdout(output), redirect_stderr(output):
                self.assertEqual(main(), 0)
            call.assert_not_called()
            self.assertFalse(self.path.exists())
            self.assertIn("Dry run", output.getvalue())
