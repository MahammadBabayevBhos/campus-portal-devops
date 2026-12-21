import logging
import threading
import time

from psycopg_pool import ConnectionPool

log = logging.getLogger(__name__)

SCHEMA = """
CREATE TABLE IF NOT EXISTS announcements (
    id         SERIAL PRIMARY KEY,
    title      VARCHAR(120) NOT NULL,
    body       VARCHAR(1000) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS counters (
    name  VARCHAR(40) PRIMARY KEY,
    value BIGINT NOT NULL DEFAULT 0
);
INSERT INTO counters (name, value) VALUES ('visits', 0) ON CONFLICT (name) DO NOTHING;
"""


class Database:
    """Small wrapper around a lazy connection pool.

    The pool is opened without waiting for the server, so the API starts and
    answers health checks even while PostgreSQL is down (e.g. Worker 2 maintenance).
    """

    def __init__(self, settings):
        conninfo = (
            f"host={settings.db_host} port={settings.db_port} dbname={settings.db_name} "
            f"user={settings.db_user} password={settings.db_password} connect_timeout=2"
        )
        # check= drops connections that died with a database restart before use,
        # so the first request after a restart does not fail
        self.pool = ConnectionPool(
            conninfo,
            min_size=1,
            max_size=5,
            timeout=2,
            open=False,
            check=ConnectionPool.check_connection,
        )
        self._schema_ready = False
        self._lock = threading.Lock()

    def start(self):
        self.pool.open(wait=False)
        threading.Thread(target=self._init_schema_loop, daemon=True).start()

    def _init_schema_loop(self):
        delay = 1
        while not self._schema_ready:
            try:
                self.ensure_schema()
                log.info("database schema ready")
            except Exception as exc:  # noqa: BLE001 - keep retrying on any DB error
                log.warning("database not ready yet: %s", exc)
                time.sleep(delay)
                delay = min(delay * 2, 15)

    def ensure_schema(self):
        with self._lock:
            if self._schema_ready:
                return
            with self.pool.connection() as conn:
                conn.execute(SCHEMA)
            self._schema_ready = True

    def ping(self) -> bool:
        # second try gets a fresh connection if the first one was left over
        # from before a database restart
        for _ in range(2):
            try:
                with self.pool.connection(timeout=2) as conn:
                    conn.execute("SELECT 1")
                return True
            except Exception:  # noqa: BLE001
                continue
        return False

    def list_announcements(self, limit=20):
        self.ensure_schema()
        with self.pool.connection() as conn:
            rows = conn.execute(
                "SELECT id, title, body, created_at FROM announcements ORDER BY id DESC LIMIT %s",
                (limit,),
            ).fetchall()
        return [
            {"id": r[0], "title": r[1], "body": r[2], "created_at": r[3].isoformat()}
            for r in rows
        ]

    def add_announcement(self, title, body):
        self.ensure_schema()
        with self.pool.connection() as conn:
            row = conn.execute(
                "INSERT INTO announcements (title, body) VALUES (%s, %s) RETURNING id",
                (title, body),
            ).fetchone()
        return row[0]

    def increment_visits(self):
        self.ensure_schema()
        with self.pool.connection() as conn:
            row = conn.execute(
                "UPDATE counters SET value = value + 1 WHERE name = 'visits' RETURNING value"
            ).fetchone()
        return row[0]
