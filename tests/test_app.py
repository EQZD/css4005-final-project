import pytest
from fastapi.testclient import TestClient

from app.config import ConfigError, load_settings
from app.main import create_app
from app.security import check_password

GOOD_KEY = "x" * 40


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_KEY", GOOD_KEY)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("BUCKET", str(tmp_path / "uploads"))
    monkeypatch.setenv("APP_OWNER", "Test Student 123")
    monkeypatch.setenv("PASSWORD_MIN_LENGTH", "15")
    monkeypatch.setenv("PASSWORD_REQUIRE_SYMBOL", "false")
    with TestClient(create_app()) as c:
        yield c


def test_health_and_ready(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    r = client.get("/readyz")
    assert r.status_code == 200
    assert r.json()["checks"] == {"db": True, "storage": True}


def test_home_and_info_show_owner(client):
    assert "Test Student 123" in client.get("/").text
    info = client.get("/info").json()
    assert info["owner"] == "Test Student 123"
    assert info["db_engine"] == "sqlite"


def test_items_crud(client):
    r = client.post("/api/items", json={"title": "Lab 1", "description": "docker"})
    assert r.status_code == 201
    item_id = r.json()["id"]
    assert client.get(f"/api/items/{item_id}").json()["title"] == "Lab 1"
    r = client.put(f"/api/items/{item_id}", json={"title": "Lab 1 v2"})
    assert r.json()["title"] == "Lab 1 v2"
    assert len(client.get("/api/items").json()) == 1
    assert client.delete(f"/api/items/{item_id}").status_code == 204
    assert client.get(f"/api/items/{item_id}").status_code == 404


def test_attachment_roundtrip(client):
    item_id = client.post("/api/items", json={"title": "with file"}).json()["id"]
    r = client.post(f"/api/items/{item_id}/attachment", files={"file": ("a.txt", b"hello", "text/plain")})
    assert r.json()["attachment_name"] == "a.txt"
    assert client.get(f"/api/items/{item_id}/attachment").content == b"hello"


def test_metrics(client):
    client.post("/api/items", json={"title": "m"})
    body = client.get("/metrics").text
    assert "http_requests_total" in body
    assert "items_total 1.0" in body
    assert "db_up 1.0" in body


def test_password_checker(client):
    weak = client.post("/api/admin/check-password", json={"password": "password"}).json()
    assert weak["ok"] is False
    assert weak["rules"]["not_common"] is False
    assert check_password("Str0ng!Passw0rd#2026")["ok"] is True
    assert check_password("Short1!", min_length=12)["rules"]["min_length"] is False


def test_variant_password_policy_allows_no_symbol_but_requires_15_characters(client):
    allowed = client.post("/api/admin/check-password", json={"password": "abcdefghijklmnop"}).json()
    assert allowed["ok"] is True
    assert allowed["min_length"] == 15
    assert allowed["require_symbol"] is False

    too_short = client.post("/api/admin/check-password", json={"password": "abcdefghijklmn"}).json()
    assert too_short["ok"] is False
    assert too_short["rules"]["min_length"] is False


def test_s3_health_check_uses_a_bounded_request(monkeypatch):
    import boto3

    from app.storage import S3Storage

    clients = []
    checks = []

    class FakeS3Client:
        def get_bucket_location(self, **_kwargs):
            checks.append(True)
            return {"LocationConstraint": "eu-central-1"}

    def fake_client(service_name, **kwargs):
        assert service_name == "s3"
        clients.append(kwargs.get("config"))
        return FakeS3Client()

    monkeypatch.setattr(boto3, "client", fake_client)
    storage = S3Storage("test-bucket")

    assert storage.check() is True
    assert storage.check() is True
    assert len(checks) == 1
    assert clients[0] is None
    assert clients[1].connect_timeout == 1
    assert clients[1].read_timeout == 2
    assert clients[1].retries["total_max_attempts"] == 1


def test_s3_health_check_does_not_queue_concurrent_probes(monkeypatch):
    from time import monotonic

    import boto3

    from app.storage import S3Storage

    class FakeS3Client:
        def get_bucket_location(self, **_kwargs):
            raise AssertionError("a concurrent probe must not start another request")

    monkeypatch.setattr(boto3, "client", lambda *_args, **_kwargs: FakeS3Client())
    storage = S3Storage("test-bucket")
    storage._health_result = True
    storage._health_checked_at = monotonic() - 61
    storage._health_lock.acquire()
    try:
        assert storage.check() is True
    finally:
        storage._health_lock.release()


def test_secret_key_required(monkeypatch):
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("SECRET_KEY", "too-short")
    with pytest.raises(ConfigError):
        load_settings()


def test_secrets_from_files(tmp_path, monkeypatch):
    (tmp_path / "key").write_text(GOOD_KEY + "\n")
    (tmp_path / "pw").write_text("p@ss/word")
    monkeypatch.delenv("SECRET_KEY", raising=False)
    monkeypatch.setenv("SECRET_KEY_FILE", str(tmp_path / "key"))
    monkeypatch.setenv("DB_PASSWORD_FILE", str(tmp_path / "pw"))
    monkeypatch.setenv("DB_URL", "postgresql+psycopg://app_rw:${DB_PASSWORD}@db:5432/campus")
    s = load_settings()
    assert s.secret_key == GOOD_KEY
    assert s.db_url == "postgresql+psycopg://app_rw:p%40ss%2Fword@db:5432/campus"
    assert s.db_engine == "postgresql"
