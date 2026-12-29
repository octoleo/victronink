CREATE TABLE IF NOT EXISTS settings (
    name TEXT PRIMARY KEY,
    value BYTEA NOT NULL
);

CREATE TABLE IF NOT EXISTS readers (
    ref TEXT PRIMARY KEY,
    proof TEXT,
    code TEXT,
    expires BIGINT NOT NULL,
    status TEXT NOT NULL,
    phone TEXT,
    token TEXT UNIQUE,
    delivery BYTEA,
    revision TEXT,
    site BIGINT,
    name TEXT,
    credential BYTEA
);

CREATE TABLE IF NOT EXISTS pending (
    sid TEXT PRIMARY KEY,
    ref TEXT NOT NULL,
    expires BIGINT NOT NULL,
    credential BYTEA NOT NULL
);

CREATE TABLE IF NOT EXISTS revocations (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    credential BYTEA NOT NULL,
    due BIGINT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS readers_expiry ON readers (status, expires);
CREATE INDEX IF NOT EXISTS pending_expiry ON pending (expires);
CREATE INDEX IF NOT EXISTS pending_reader ON pending (ref);
CREATE INDEX IF NOT EXISTS revocations_due ON revocations (due);
