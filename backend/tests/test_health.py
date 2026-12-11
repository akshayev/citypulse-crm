import backend.main as main
from backend.pipeline import retry_worker
import pytest
from fastapi.testclient import TestClient
from backend.main import app

client = TestClient(app)


@pytest.fixture(autouse=True)
def _restore_dlq_heartbeat():
    """Snapshot/restore the module global these tests mutate, so the readiness
    tests stay self-contained regardless of ordering or future additions."""
    saved = retry_worker.last_beat
    saved_sched = main.scheduler.last_beat
    yield
    retry_worker.last_beat = saved
    main.scheduler.last_beat = saved_sched


def test_read_health():
    response = client.get("/api/health")
    assert response.status_code == 200
    assert response.json() == {"status": "healthy", "service": "citypulse-crm-backend"}


def test_readiness_ok(mocker):
    """DB reachable + fresh DLQ and scheduler heartbeats → 200 ready."""
    mocker.patch("backend.api.health._db_ping", return_value=None)
    retry_worker.last_beat = main.time.monotonic()
    main.scheduler.last_beat = main.time.monotonic()

    response = client.get("/api/health/ready")
    assert response.status_code == 200
    body = response.json()
    assert body["status"] == "ready"
    assert body["checks"] == {"db": True, "dlq_worker": True, "scheduler": True}


def test_readiness_db_down(mocker):
    """DB unreachable → 503 not_ready, db check False."""
    mocker.patch(
        "backend.api.health._db_ping", side_effect=Exception("connection refused")
    )
    retry_worker.last_beat = main.time.monotonic()

    response = client.get("/api/health/ready")
    assert response.status_code == 503
    body = response.json()
    assert body["status"] == "not_ready"
    assert body["checks"]["db"] is False


def test_readiness_dlq_stale(mocker):
    """A stale DLQ heartbeat → 503 even when the DB is fine."""
    mocker.patch("backend.api.health._db_ping", return_value=None)
    # Push the heartbeat well past the staleness window.
    retry_worker.last_beat = (
        main.time.monotonic() - main.settings.dlq_heartbeat_max_age_seconds - 10
    )

    response = client.get("/api/health/ready")
    assert response.status_code == 503
    assert response.json()["checks"]["dlq_worker"] is False


def test_readiness_scheduler_dead(mocker):
    """A scheduler that stopped beating long ago → 503."""
    mocker.patch("backend.api.health._db_ping", return_value=None)
    retry_worker.last_beat = main.time.monotonic()
    main.scheduler.last_beat = main.time.monotonic() - 10_000
    response = client.get("/api/health/ready")
    assert response.status_code == 503
    assert response.json()["checks"]["scheduler"] is False
