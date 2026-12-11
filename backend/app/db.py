from datetime import datetime, timezone
import threading
from typing import Any, Callable

from app.models import InstanceHit, RequestLogEntry

CREATE_TABLE_SQL = """
CREATE TABLE IF NOT EXISTS request_logs (
    id SERIAL PRIMARY KEY,
    instance_id VARCHAR(64) NOT NULL,
    az VARCHAR(32) NOT NULL,
    cpu_percent FLOAT NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
"""

INSERT_LOG_SQL = """
INSERT INTO request_logs (instance_id, az, cpu_percent)
VALUES (%s, %s, %s);
"""

COUNT_TOTAL_SQL = "SELECT COUNT(*) FROM request_logs;"

GROUP_BY_INSTANCE_SQL = """
SELECT instance_id, COUNT(*) AS hit_count
FROM request_logs
GROUP BY instance_id
ORDER BY hit_count DESC, instance_id ASC;
"""

RECENT_LOGS_SQL = """
SELECT id, instance_id, az, cpu_percent, created_at
FROM request_logs
ORDER BY id DESC
LIMIT 10;
"""


def _default_pool_factory(minconn: int, maxconn: int, dsn: str) -> Any:
    from psycopg2.pool import ThreadedConnectionPool

    return ThreadedConnectionPool(
        minconn=minconn,
        maxconn=maxconn,
        dsn=dsn,
        connect_timeout=3,
    )


def _format_timestamp(value: Any) -> str:
    if isinstance(value, datetime):
        dt = value if value.tzinfo else value.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return str(value)


class DatabaseClient:
    def __init__(
        self,
        database_url: str,
        pool_factory: Callable[[int, int, str], Any] | None = None,
    ) -> None:
        self.database_url = database_url
        self._pool_factory = pool_factory or _default_pool_factory
        self._pool: Any = None
        self._schema_ready = False
        self._lock = threading.Lock()

    def init_pool(self) -> None:
        with self._lock:
            if self._pool is None:
                self._pool = self._pool_factory(1, 10, self.database_url)

    def close_pool(self) -> None:
        with self._lock:
            if self._pool is not None:
                try:
                    self._pool.closeall()
                finally:
                    self._pool = None
                    self._schema_ready = False

    def _reset_pool(self) -> None:
        self.close_pool()

    def _get_pool(self) -> Any:
        with self._lock:
            if self._pool is None:
                self._pool = self._pool_factory(1, 10, self.database_url)
            return self._pool

    def ensure_schema(self) -> None:
        pool = self._get_pool()
        conn = pool.getconn()
        broken = False
        try:
            with conn.cursor() as cur:
                cur.execute(CREATE_TABLE_SQL)
            conn.commit()
            self._schema_ready = True
        except Exception:
            broken = True
            raise
        finally:
            try:
                pool.putconn(conn, close=broken or bool(getattr(conn, "closed", 0)))
            except Exception:
                pass
            if broken:
                self._reset_pool()

    def check_health(self) -> bool:
        try:
            pool = self._get_pool()
            conn = pool.getconn()
            broken = False
            try:
                with conn.cursor() as cur:
                    cur.execute("SELECT 1;")
                    row = cur.fetchone()
                    return bool(row and row[0] == 1)
            except Exception:
                broken = True
                return False
            finally:
                try:
                    pool.putconn(conn, close=broken or bool(getattr(conn, "closed", 0)))
                except Exception:
                    pass
                if broken:
                    self._reset_pool()
        except Exception:
            self._reset_pool()
            return False

    def record_and_summarize(
        self, instance_id: str, az: str, cpu_percent: float
    ) -> tuple[int, list[InstanceHit], list[RequestLogEntry]]:
        pool = self._get_pool()
        conn = pool.getconn()
        broken = False
        try:
            with conn.cursor() as cur:
                if not self._schema_ready:
                    cur.execute(CREATE_TABLE_SQL)
                    self._schema_ready = True
                cur.execute(INSERT_LOG_SQL, (instance_id, az, float(cpu_percent)))
                cur.execute(COUNT_TOTAL_SQL)
                total_row = cur.fetchone()
                total_hits = int(total_row[0]) if total_row else 0

                cur.execute(GROUP_BY_INSTANCE_SQL)
                grouped_rows = cur.fetchall()

                cur.execute(RECENT_LOGS_SQL)
                recent_rows = cur.fetchall()

            conn.commit()

            hits_by_instance = [
                InstanceHit(
                    instance_id=str(row[0]),
                    count=int(row[1]),
                    share_percent=round((int(row[1]) / total_hits) * 100.0, 1)
                    if total_hits > 0
                    else 0.0,
                )
                for row in grouped_rows
            ]

            recent_logs = [
                RequestLogEntry(
                    id=int(row[0]),
                    instance_id=str(row[1]),
                    az=str(row[2]),
                    cpu_percent=round(float(row[3]), 1),
                    created_at=_format_timestamp(row[4]),
                )
                for row in recent_rows
            ]

            return total_hits, hits_by_instance, recent_logs
        except Exception:
            broken = True
            try:
                conn.rollback()
            except Exception:
                pass
            raise
        finally:
            try:
                pool.putconn(conn, close=broken or bool(getattr(conn, "closed", 0)))
            except Exception:
                pass
            if broken:
                self._reset_pool()
