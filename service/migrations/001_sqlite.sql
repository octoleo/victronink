CREATE TABLE IF NOT EXISTS settings (
    name TEXT PRIMARY KEY,
    value BLOB NOT NULL
);

CREATE TABLE IF NOT EXISTS readers (
    ref TEXT PRIMARY KEY,
    proof TEXT,
    code TEXT,
    expires INTEGER NOT NULL,
    status TEXT NOT NULL,
    phone TEXT,
    token TEXT UNIQUE,
    delivery BLOB,
    revision TEXT,
    site INTEGER,
    name TEXT,
    credential BLOB
);

CREATE TABLE IF NOT EXISTS pending (
    sid TEXT PRIMARY KEY,
    ref TEXT NOT NULL,
    expires INTEGER NOT NULL,
    credential BLOB NOT NULL
);

CREATE TABLE IF NOT EXISTS revocations (
    id INTEGER PRIMARY KEY,
    credential BLOB NOT NULL,
    due INTEGER NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS readers_expiry ON readers (status, expires);
CREATE INDEX IF NOT EXISTS pending_expiry ON pending (expires);
CREATE INDEX IF NOT EXISTS pending_reader ON pending (ref);
CREATE INDEX IF NOT EXISTS revocations_due ON revocations (due);
