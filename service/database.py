"""Transactional storage for a single victronink process.

SQL in the service is static. Each question mark denotes a parameter and
all values are bound by the driver. Keep database transactions short and
synchronous. No network awaits may occur inside a "with db" block.
"""
from pathlib import Path
import sqlite3

MIGRATIONS = Path(__file__).with_name("migrations")
SCHEMA_VERSION = 1


class Postgres:
    """The subset of the SQLite connection API used by the service."""

    def __init__(self, dsn):
        import psycopg
        from psycopg.rows import dict_row

        self.connection = psycopg.connect(
            dsn, autocommit=True, row_factory=dict_row, connect_timeout=5,
            application_name="victronink",
        )
        self.connection.execute("SET statement_timeout = '5s'")
        self.connection.execute("SET lock_timeout = '2s'")
        self._transaction = None

    def execute(self, sql, params=()):
        if not params:
            return self.connection.execute(sql)
        return self.connection.execute(sql.replace("?", "%s"), params)

    def __enter__(self):
        if self._transaction is not None:
            raise RuntimeError("Nested service transactions are unsupported")
        transaction = self.connection.transaction()
        transaction.__enter__()
        self._transaction = transaction
        return self

    def __exit__(self, *exc):
        transaction, self._transaction = self._transaction, None
        return transaction.__exit__(*exc)

    def close(self):
        self.connection.close()


def _migrate(db, engine):
    db.execute("CREATE TABLE IF NOT EXISTS energy_migrations (version INTEGER PRIMARY KEY)")
    applied = db.execute("SELECT version FROM energy_migrations ORDER BY version").fetchall()
    versions = [row["version"] for row in applied]
    if versions != list(range(1, len(versions) + 1)) or len(versions) > SCHEMA_VERSION:
        raise RuntimeError("Unsupported victronink database version")
    for version in range(len(versions) + 1, SCHEMA_VERSION + 1):
        migration = MIGRATIONS / f"{version:03}_{engine}.sql"
        sql = migration.read_text(encoding="utf-8")
        with db:
            if engine == "sqlite":
                # executescript commits an existing transaction before starting.
                # Start the DDL transaction inside the script and keep it open
                # through the version insert. The context commits or rolls back.
                db.executescript("BEGIN IMMEDIATE;\n" + sql)
            else:
                db.execute(sql)
            db.execute("INSERT INTO energy_migrations(version) VALUES (?)", (version,))


def open_database(filename):
    """Accept a local SQLite path or an explicit PostgreSQL connection URI."""
    location = str(filename)
    if location.startswith(("postgresql://", "postgres://")):
        engine, db = "postgresql", Postgres(location)
    elif not location or "://" in location:
        raise ValueError("ENERGY_DB must be a SQLite path or a PostgreSQL URI")
    else:
        engine = "sqlite"
        db = sqlite3.connect(location, check_same_thread=False)
        db.row_factory = sqlite3.Row
    try:
        if engine == "sqlite":
            db.execute("PRAGMA secure_delete = ON")
        _migrate(db, engine)
        return db
    except BaseException:
        db.close()
        raise
