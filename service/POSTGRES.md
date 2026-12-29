# PostgreSQL storage

For a hosted pilot, give the service a dedicated PostgreSQL database and a role that owns its application schema. Set `ENERGY_DB` to the PostgreSQL connection URI through the service’s secret manager. Use TLS with certificate and host verification for a remote database. Keep `ENERGY_KEY` stable and back it up independently. A local SQLite file path remains usable for development. Demo mode always uses SQLite in memory.

Deploy `database.py` and the entire `migrations/` directory beside `main.py`. The first startup applies the numbered SQL migrations for the chosen engine in order. Each migration commits its version entry with its schema changes. A newer or incomplete migration history stops startup. Changing the database URI does not copy existing reader records between databases.

Run one worker. Browser sessions, request limits and grant locks still live in that process. The service uses one synchronous connection, so keep the database nearby. Restart the worker if the database connection is lost. The health endpoint checks the connection.

For upgrades, stop the worker, take a database backup with `pg_dump` and keep the corresponding key separately. Restore into an isolated empty database with `pg_restore`, verify the schema version and key, and test using synthetic credentials before switching over. Do not activate a second worker against restored live grants. To roll back a schema change, restore the saved database with its matching service revision and key.

## Local integration tests

Run from the service directory as a regular user with the service dependencies installed. The extra test dependency starts a disposable PostgreSQL instance on loopback with a random password. Tests use their own databases and ignore the configured application database.

```bash
python -m pip install pgserver==0.1.4
ENERGY_TEST_POSTGRES=1 python -m unittest -v test_database
```

The test cluster stops and its temporary directory is removed after the run. The normal SQLite tests run without `pgserver`.
