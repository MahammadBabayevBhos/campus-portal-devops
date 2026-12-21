import os
import pathlib
import re

from portal.config import load_settings

# k8s/app/backend.yaml, seen from app/backend/tests/
MANIFEST = pathlib.Path(__file__).resolve().parents[3] / "k8s" / "app" / "backend.yaml"


def test_settings_load_with_the_manifest_environment(monkeypatch):
    """The API must start with exactly the variables the Deployment sets.

    v1.2.0 read DATABASE_HOST while the manifest still set DB_HOST: unit tests
    passed, the new pods crash-looped and the release was rolled back.
    """
    names = set(re.findall(r"name: ([A-Z][A-Z0-9_]+)", MANIFEST.read_text()))
    assert "DB_PASSWORD" in names, "env block not found in the manifest"
    for key in list(os.environ):
        if key.startswith(("DB_", "DATABASE_")):
            monkeypatch.delenv(key)
    for name in names:
        monkeypatch.setenv(name, "5432" if name.endswith("_PORT") else "test")

    settings = load_settings()

    assert settings.db_host == "test"
    assert settings.db_port == 5432


def test_database_host_new_name_wins(monkeypatch):
    monkeypatch.setenv("DB_HOST", "old")
    monkeypatch.setenv("DATABASE_HOST", "new")
    assert load_settings().db_host == "new"
