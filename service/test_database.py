"""SQLite checks and opt-in integration tests with a throwaway PostgreSQL cluster."""
from contextlib import closing
import os
from pathlib import Path
import secrets
import socket
import tempfile
import unittest
from unittest.mock import patch

from database import open_database, SCHEMA_VERSION


def check_storage(test, location):
    """Exercise values that must survive migrations and driver adaptation."""
    name, credential = "Gîte ? 100% O'Brien", b"\x00\x01\xff"
    with closing(open_database(location)) as db:
        with db:
            db.execute("INSERT INTO readers(ref,status,expires,site,name,credential) "
                       "VALUES(?,?,?,?,?,?)", ("id", "active", 2200000000, 10, name, credential))
        with test.assertRaisesRegex(ValueError, "abort"):
            with db:
                db.execute("DELETE FROM readers WHERE ref=?", ("id",))
                db.execute("INSERT INTO revocations(credential,due) VALUES(?,?)", (credential, 10))
                raise ValueError("abort")
        test.assertIsNone(db.execute("SELECT * FROM revocations").fetchone())
    with closing(open_database(location)) as db:
        applied = db.execute("SELECT version FROM energy_migrations ORDER BY version").fetchall()
        test.assertEqual([r["version"] for r in applied], list(range(1, SCHEMA_VERSION + 1)))
        row = db.execute("SELECT * FROM readers WHERE ref=?", ("id",)).fetchone()
        test.assertEqual((row["name"], row["credential"], row["expires"]), (name, credential, 2200000000))
        with db:
            changed = db.execute("UPDATE readers SET name=? WHERE ref=? AND credential=?",
                                 ("Changed", "id", b"other"))
            test.assertEqual(changed.rowcount, 0)
            db.execute("INSERT INTO revocations(credential,due) VALUES(?,?)", (credential, 10))
        test.assertGreater(db.execute("SELECT id FROM revocations").fetchone()["id"], 0)


class SQLiteTests(unittest.TestCase):
    def test_storage(self):
        with tempfile.TemporaryDirectory() as directory:
            check_storage(self, Path(directory) / "energy.db")

    def test_future_version(self):
        with tempfile.TemporaryDirectory() as directory:
            location = Path(directory) / "energy.db"
            with closing(open_database(location)) as db, db:
                db.execute("INSERT INTO energy_migrations(version) VALUES(?)", (SCHEMA_VERSION + 1,))
            with self.assertRaisesRegex(RuntimeError, "database version"):
                open_database(location)

    def test_unsupported_uri(self):
        with self.assertRaisesRegex(ValueError, "ENERGY_DB"):
            open_database("other://invalid")


if os.environ.get("ENERGY_TEST_POSTGRES") == "1":
    import pgserver
    import psycopg
    import test_service

    class PostgresTests(test_service.PairTest):
        """Run the same phone and reader tests as SQLite, each with its own DB."""

        @classmethod
        def setUpClass(cls):
            super().setUpClass()
            temporary = tempfile.TemporaryDirectory(prefix="energy-pg-")
            cls.addClassCleanup(temporary.cleanup)
            root = Path(temporary.name)
            with socket.socket(socket.AF_INET) as probe:
                probe.bind(("127.0.0.1", 0))
                port = probe.getsockname()[1]
            password = secrets.token_urlsafe(32)
            password_file = root / "password"
            password_file.write_text(password + "\n", encoding="ascii")
            data = root / "data"
            pgserver.initdb(["--auth=scram-sha-256", "--encoding=UTF8", "-U", "energy",
                             "--pwfile=" + str(password_file)], pgdata=data)
            password_file.unlink()
            pgserver.pg_ctl(["-w", "-o", f'-h 127.0.0.1 -p {port} -k ""',
                             "-l", str(root / "log"), "start"], pgdata=data)
            cls.addClassCleanup(pgserver.pg_ctl, ["-w", "stop"], pgdata=data)
            cls.base = f"postgresql://energy:{password}@127.0.0.1:{port}/"

        async def asyncSetUp(self):
            name = "test_" + secrets.token_hex(6)
            with psycopg.connect(self.base + "postgres", autocommit=True) as db:
                db.execute(psycopg.sql.SQL("CREATE DATABASE {}").format(psycopg.sql.Identifier(name)))
            self.location = self.base + name
            with patch("main.open_database", lambda _: open_database(self.location)):
                await super().asyncSetUp()

        def test_storage(self):
            check_storage(self, self.location)


if __name__ == "__main__":
    unittest.main()
