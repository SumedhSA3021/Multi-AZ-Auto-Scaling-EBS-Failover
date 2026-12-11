from unittest.mock import MagicMock, patch
from fastapi.testclient import TestClient

from app.main import create_app
from app.models import ChaosResponse, InstanceHit, NodeMetadata, RequestLogEntry


def _make_client(db_healthy: bool = True) -> tuple[TestClient, MagicMock, MagicMock]:
    mock_db = MagicMock()
    mock_db.check_health.return_value = db_healthy
    mock_db.record_and_summarize.return_value = (
        4,
        [
            InstanceHit(instance_id="i-0123456789abcdef0", count=3, share_percent=75.0),
            InstanceHit(instance_id="i-0fedcba9876543210", count=1, share_percent=25.0),
        ],
        [
            RequestLogEntry(
                id=4,
                instance_id="i-0123456789abcdef0",
                az="ap-southeast-2a",
                cpu_percent=24.3,
                created_at="2026-12-09T06:00:00Z",
            )
        ],
    )

    mock_chaos = MagicMock()
    mock_chaos.start_cpu_stress.return_value = ChaosResponse(
        status="started",
        duration_seconds=60,
        intensity=80,
    )

    metadata = NodeMetadata(
        instance_id="i-0123456789abcdef0",
        az="ap-southeast-2a",
        local_ipv4="172.31.1.10",
    )

    app = create_app(
        db_client=mock_db,
        chaos_controller=mock_chaos,
        metadata_provider=lambda: metadata,
    )
    return TestClient(app), mock_db, mock_chaos


def test_health_endpoint_returns_200_when_db_connected() -> None:
    client, _, _ = _make_client(db_healthy=True)
    response = client.get("/api/health")

    assert response.status_code == 200
    assert response.json() == {"status": "healthy", "db": "connected"}
    assert response.headers["X-Content-Type-Options"] == "nosniff"
    assert response.headers["X-Frame-Options"] == "DENY"


def test_health_endpoint_returns_503_when_db_disconnected() -> None:
    client, _, _ = _make_client(db_healthy=False)
    response = client.get("/api/health")

    assert response.status_code == 503
    assert response.json() == {"status": "unhealthy", "db": "disconnected"}


def test_telemetry_endpoint_returns_metrics_and_distribution() -> None:
    client, mock_db, _ = _make_client(db_healthy=True)
    with (
        patch("app.main.psutil.cpu_percent", return_value=24.3),
        patch("app.main.psutil.virtual_memory", return_value=MagicMock(percent=41.2)),
    ):
        response = client.get("/api/telemetry")

    assert response.status_code == 200
    body = response.json()
    assert body["instance_id"] == "i-0123456789abcdef0"
    assert body["az"] == "ap-southeast-2a"
    assert body["cpu_percent"] == 24.3
    assert body["memory_percent"] == 41.2
    assert body["db_status"] == "connected"
    assert body["total_hits"] == 4
    assert len(body["hits_by_instance"]) == 2
    assert len(body["recent_logs"]) == 1
    mock_db.record_and_summarize.assert_called_once_with(
        instance_id="i-0123456789abcdef0",
        az="ap-southeast-2a",
        cpu_percent=24.3,
    )


def test_telemetry_endpoint_returns_503_on_db_error_without_leaking_details() -> None:
    client, mock_db, _ = _make_client(db_healthy=True)
    mock_db.record_and_summarize.side_effect = RuntimeError("secret-password-in-error")

    with (
        patch("app.main.psutil.cpu_percent", return_value=15.0),
        patch("app.main.psutil.virtual_memory", return_value=MagicMock(percent=30.0)),
    ):
        response = client.get("/api/telemetry")

    assert response.status_code == 503
    assert "secret-password" not in response.text


def test_chaos_cpu_endpoint_triggers_stress_worker() -> None:
    client, _, mock_chaos = _make_client(db_healthy=True)
    response = client.post("/api/chaos/cpu", json={"duration_seconds": 60, "intensity": 80})

    assert response.status_code == 200
    assert response.json() == {"status": "started", "duration_seconds": 60, "intensity": 80}
    mock_chaos.start_cpu_stress.assert_called_once_with(duration_seconds=60, intensity=80)
