import hashlib
import logging
import time

from flask import Flask, Response, g, jsonify, request
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    Counter,
    Gauge,
    Histogram,
    Info,
    generate_latest,
)

from .config import load_settings
from .db import Database

REQUESTS = Counter(
    "portal_http_requests_total",
    "HTTP requests handled by the API",
    ["method", "route", "status"],
)
LATENCY = Histogram(
    "portal_http_request_duration_seconds",
    "API response time",
    ["route"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5),
)
DB_UP = Gauge("portal_db_up", "1 if the API can reach PostgreSQL")
APP_INFO = Info("portal_app", "Running portal version")

# Optional features of this version; the web page shows a card only when listed here
FEATURES: list[str] = []


def create_app(settings=None, db=None):
    settings = settings or load_settings()
    app = Flask(__name__)
    app.config["SETTINGS"] = settings
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s"
    )

    if db is None:
        db = Database(settings)
        db.start()
    app.config["DB"] = db
    APP_INFO.info({"version": settings.version, "commit": settings.commit})
    app.logger.info(
        "Campus Portal API v%s (%s) starting on %s (%s)",
        settings.version,
        settings.commit,
        settings.pod_name,
        settings.node_name,
    )

    @app.before_request
    def _start_timer():
        g.started = time.perf_counter()

    @app.after_request
    def _record(resp):
        route = request.url_rule.rule if request.url_rule else "unmatched"
        if route != "/metrics":
            REQUESTS.labels(request.method, route, str(resp.status_code)).inc()
            LATENCY.labels(route).observe(
                time.perf_counter() - g.get("started", time.perf_counter())
            )
        resp.headers["X-Served-By"] = settings.pod_name
        return resp

    def served_by():
        return {
            "version": settings.version,
            "commit": settings.commit,
            "pod": settings.pod_name,
            "node": settings.node_name,
        }

    def db_unavailable(exc):
        app.logger.warning("database error: %s", exc)
        DB_UP.set(0)
        return jsonify(error="database unavailable", **served_by()), 503

    @app.get("/api/health/live")
    def live():
        return jsonify(status="ok")

    @app.get("/api/health/ready")
    def ready():
        # Readiness does not depend on PostgreSQL: the API stays in the Service
        # and reports a degraded state instead of disappearing.
        return jsonify(status="ok")

    @app.get("/api/health/deep")
    def deep():
        # Full chain check used by the blackbox probe: API -> PostgreSQL
        if db.ping():
            DB_UP.set(1)
            return jsonify(status="ok", database="up")
        DB_UP.set(0)
        return jsonify(status="degraded", database="down"), 503

    @app.get("/api/info")
    def info():
        db_ok = db.ping()
        DB_UP.set(1 if db_ok else 0)
        return jsonify(
            status="ok" if db_ok else "degraded",
            database="up" if db_ok else "down",
            features=FEATURES,
            **served_by(),
        )

    @app.get("/api/announcements")
    def announcements():
        try:
            items = db.list_announcements()
        except Exception as exc:  # noqa: BLE001
            return db_unavailable(exc)
        DB_UP.set(1)
        return jsonify(items=items, **served_by())

    @app.post("/api/announcements")
    def add_announcement():
        data = request.get_json(silent=True) or {}
        title = str(data.get("title", "")).strip()
        body = str(data.get("body", "")).strip()
        if not title or len(title) > 120 or len(body) > 1000:
            return jsonify(
                error="title is required (max 120 chars), body max 1000 chars"
            ), 400
        try:
            new_id = db.add_announcement(title, body)
        except Exception as exc:  # noqa: BLE001
            return db_unavailable(exc)
        return jsonify(id=new_id, **served_by()), 201

    @app.post("/api/visits")
    def visits():
        try:
            count = db.increment_visits()
        except Exception as exc:  # noqa: BLE001
            return db_unavailable(exc)
        DB_UP.set(1)
        return jsonify(visits=count, **served_by())

    @app.get("/api/work")
    def work():
        # CPU-bound endpoint used by the autoscaling demo.
        ms = min(max(request.args.get("ms", default=100, type=int), 1), 500)
        deadline = time.perf_counter() + ms / 1000
        digest = b"campus"
        rounds = 0
        while time.perf_counter() < deadline:
            digest = hashlib.sha256(digest).digest()
            rounds += 1
        return jsonify(rounds=rounds, **served_by())

    @app.get("/metrics")
    def metrics():
        return Response(generate_latest(), mimetype=CONTENT_TYPE_LATEST)

    return app
