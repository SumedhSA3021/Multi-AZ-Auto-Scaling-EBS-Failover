from datetime import datetime, timezone
from unittest.mock import MagicMock

from app.db import CREATE_TABLE_SQL, DatabaseClient


def _build_mock_pool(cursor: MagicMock) -> tuple[MagicMock, MagicMock]:
    conn = MagicMock()
    conn.closed = 0
    conn.cursor.return_value.__enter__.return_value = cursor
    pool = MagicMock()
    pool.getconn.return_value = conn
    return pool, conn


def test_ensure_schema_executes_table_ddl() -> None:
    cursor = MagicMock()
    pool, conn = _build_mock_pool(cursor)

    db = DatabaseClient("postgresql://user:pass@localhost:5432/stratapulse", pool_factory=lambda *_: pool)
    db.ensure_schema()

    cursor.execute.assert_called_once_with(CREATE_TABLE_SQL)
    conn.commit.assert_called_once()
    pool.putconn.assert_called_once_with(conn, close=False)


def test_check_health_returns_true_on_select_one() -> None:
    cursor = MagicMock()
    cursor.fetchone.return_value = (1,)
    pool, _ = _build_mock_pool(cursor)

    db = DatabaseClient("postgresql://user:pass@localhost:5432/stratapulse", pool_factory=lambda *_: pool)

    assert db.check_health() is True
    cursor.execute.assert_called_once_with("SELECT 1;")


def test_check_health_returns_false_when_db_unreachable() -> None:
    def failing_factory(*_args: object) -> MagicMock:
        raise RuntimeError("connection refused")

    db = DatabaseClient("postgresql://user:pass@localhost:5432/stratapulse", pool_factory=failing_factory)

    assert db.check_health() is False


def test_record_and_summarize_computes_shares_and_returns_recent_logs() -> None:
    ts = datetime(2026, 12, 9, 6, 0, 0, tzinfo=timezone.utc)
    cursor = MagicMock()
    cursor.fetchone.return_value = (10,)
    cursor.fetchall.side_effect = [
        [("i-node-a", 7), ("i-node-b", 3)],
        [
            (10, "i-node-a", "ap-southeast-2a", 42.5, ts),
            (9, "i-node-b", "ap-southeast-2b", 18.0, ts),
        ],
    ]
    pool, conn = _build_mock_pool(cursor)

    db = DatabaseClient("postgresql://user:pass@localhost:5432/stratapulse", pool_factory=lambda *_: pool)
    total_hits, hits_by_instance, recent_logs = db.record_and_summarize(
        instance_id="i-node-a",
        az="ap-southeast-2a",
        cpu_percent=42.5,
    )

    assert total_hits == 10
    assert len(hits_by_instance) == 2
    assert hits_by_instance[0].instance_id == "i-node-a"
    assert hits_by_instance[0].count == 7
    assert hits_by_instance[0].share_percent == 70.0
    assert hits_by_instance[1].share_percent == 30.0
    assert len(recent_logs) == 2
    assert recent_logs[0].id == 10
    assert recent_logs[0].cpu_percent == 42.5
    conn.commit.assert_called_once()


def test_record_and_summarize_resets_pool_on_db_failover_error() -> None:
    cursor = MagicMock()
    cursor.execute.side_effect = RuntimeError("connection dropped during failover")
    pool, conn = _build_mock_pool(cursor)

    db = DatabaseClient("postgresql://user:pass@localhost:5432/stratapulse", pool_factory=lambda *_: pool)
    try:
        db.record_and_summarize("i-node-a", "ap-southeast-2a", 12.0)
        assert False
    except RuntimeError:
        pass

    conn.rollback.assert_called_once()
    pool.closeall.assert_called_once()

