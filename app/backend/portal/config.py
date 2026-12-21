import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    db_host: str
    db_port: int
    db_name: str
    db_user: str
    db_password: str
    version: str
    commit: str
    pod_name: str
    node_name: str


def load_settings() -> Settings:
    env = os.environ
    return Settings(
        # DATABASE_HOST is the new name (same as the backup tooling); DB_HOST is
        # still accepted because the running manifest and older pods use it.
        # v1.2.0 required DATABASE_HOST only and crash-looped in production.
        db_host=env.get("DATABASE_HOST") or env["DB_HOST"],
        db_port=int(env.get("DB_PORT", "5432")),
        db_name=env.get("DB_NAME", "portal"),
        db_user=env.get("DB_USER", "portal"),
        db_password=env.get("DB_PASSWORD", ""),
        version=env.get("APP_VERSION", "dev"),
        commit=env.get("GIT_COMMIT", "local"),
        pod_name=env.get("POD_NAME", os.uname().nodename),
        node_name=env.get("NODE_NAME", "local"),
    )
