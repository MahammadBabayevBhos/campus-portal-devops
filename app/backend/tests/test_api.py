import pytest

from portal.app import create_app
from portal.config import Settings


class FakeDB:
    def __init__(self, up=True):
        self.up = up
        self.items = []
        self.visits = 0

    def _check(self):
        if not self.up:
            raise ConnectionError("db down")

    def ping(self):
        return self.up

    def list_announcements(self, limit=20):
        self._check()
        return list(reversed(self.items))[:limit]

    def add_announcement(self, title, body):
        self._check()
        self.items.append(
            {
                "id": len(self.items) + 1,
                "title": title,
                "body": body,
                "created_at": "2026-01-01T00:00:00+00:00",
            }
        )
        return len(self.items)

    def increment_visits(self):
        self._check()
        self.visits += 1
        return self.visits


SETTINGS = Settings(
    db_host="db",
    db_port=5432,
    db_name="portal",
    db_user="portal",
    db_password="x",
    version="9.9.9",
    commit="abc1234",
    pod_name="backend-test",
    node_name="node-test",
)


@pytest.fixture
def db():
    return FakeDB()


@pytest.fixture
def client(db):
    return create_app(SETTINGS, db).test_client()


def test_liveness_and_readiness(client):
    assert client.get("/api/health/live").status_code == 200
    assert client.get("/api/health/ready").status_code == 200


def test_info_reports_version_and_pod(client):
    data = client.get("/api/info").get_json()
    assert data["version"] == "9.9.9"
    assert data["pod"] == "backend-test"
    assert data["database"] == "up"
    assert isinstance(data["features"], list)


def test_announcement_roundtrip(client):
    resp = client.post(
        "/api/announcements", json={"title": "Library open late", "body": "Until 22:00"}
    )
    assert resp.status_code == 201
    items = client.get("/api/announcements").get_json()["items"]
    assert items[0]["title"] == "Library open late"


def test_announcement_validation(client):
    assert client.post("/api/announcements", json={"title": ""}).status_code == 400
    assert (
        client.post("/api/announcements", json={"title": "x" * 121}).status_code == 400
    )


def test_visits_increment(client):
    assert client.post("/api/visits").get_json()["visits"] == 1
    assert client.post("/api/visits").get_json()["visits"] == 2


def test_database_down_is_reported_not_crashed(db, client):
    db.up = False
    assert client.get("/api/info").get_json()["status"] == "degraded"
    assert client.get("/api/announcements").status_code == 503
    assert client.get("/api/health/ready").status_code == 200


def test_exam_schedule(client):
    assert "exams" in client.get("/api/info").get_json()["features"]
    data = client.get("/api/exams").get_json()
    assert len(data["items"]) == 4
    assert {"code", "course", "date", "room"} <= set(data["items"][0])
    dates = [e["date"] for e in data["items"]]
    assert dates == sorted(dates)


def test_work_endpoint_is_bounded(client):
    data = client.get("/api/work?ms=5000").get_json()
    assert data["rounds"] > 0


def test_metrics_exposed(client):
    client.get("/api/info")
    body = client.get("/metrics").get_data(as_text=True)
    assert "portal_http_requests_total" in body
    assert 'portal_app_info{commit="abc1234",version="9.9.9"}' in body
