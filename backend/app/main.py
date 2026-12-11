from contextlib import asynccontextmanager
import logging
import os
from pathlib import Path
from typing import Callable

from fastapi import FastAPI, Request, Response
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
import psutil

from app.chaos import ChaosController
from app.db import DatabaseClient
from app.imds import get_node_metadata
from app.models import (
    ChaosRequest,
    ChaosResponse,
    HealthResponse,
    NodeMetadata,
    TelemetryResponse,
)

logger = logging.getLogger("stratapulse")

DEFAULT_DATABASE_URL = "postgresql://stratapulse:stratapulse@localhost:5432/stratapulse"
DEFAULT_STATIC_DIR = Path("/app/static")


def create_app(
    db_client: DatabaseClient | None = None,
    chaos_controller: ChaosController | None = None,
    metadata_provider: Callable[[], NodeMetadata] | None = None,
    static_dir: Path | None = None,
) -> FastAPI:
    db = db_client or DatabaseClient(
        os.environ.get("DATABASE_URL", DEFAULT_DATABASE_URL)
    )
    chaos = chaos_controller or ChaosController()
    get_metadata = metadata_provider or get_node_metadata
    resolved_static = static_dir or Path(
        os.environ.get("STATIC_DIR", str(DEFAULT_STATIC_DIR))
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        psutil.cpu_percent(interval=None)
        try:
            db.ensure_schema()
        except Exception:
            logger.warning("Database unavailable at startup; will initialize lazily.")
        yield
        chaos.shutdown()
        db.close_pool()

    application = FastAPI(
        title="StrataPulse",
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
        lifespan=lifespan,
    )

    @application.middleware("http")
    async def add_security_headers(request: Request, call_next) -> Response:
        response = await call_next(request)
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
        response.headers["Permissions-Policy"] = "camera=(), microphone=(), geolocation=()"
        response.headers["Content-Security-Policy"] = (
            "default-src 'self'; "
            "script-src 'self'; "
            "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; "
            "font-src 'self' https://fonts.gstatic.com; "
            "img-src 'self' data:; "
            "connect-src 'self'; "
            "frame-ancestors 'none'"
        )
        if request.url.path.startswith("/api/"):
            response.headers["Cache-Control"] = "no-store"
        return response

    @application.get("/api/health", response_model=HealthResponse)
    def health() -> JSONResponse:
        if db.check_health():
            payload = HealthResponse(status="healthy", db="connected")
            return JSONResponse(status_code=200, content=payload.model_dump())
        payload = HealthResponse(status="unhealthy", db="disconnected")
        return JSONResponse(status_code=503, content=payload.model_dump())

    @application.get("/api/telemetry", response_model=TelemetryResponse)
    def telemetry() -> JSONResponse:
        metadata = get_metadata()
        cpu_percent = round(float(psutil.cpu_percent(interval=0.1)), 1)
        memory_percent = round(float(psutil.virtual_memory().percent), 1)

        try:
            total_hits, hits_by_instance, recent_logs = db.record_and_summarize(
                instance_id=metadata.instance_id,
                az=metadata.az,
                cpu_percent=cpu_percent,
            )
        except Exception:
            logger.exception("Failed to query telemetry from PostgreSQL.")
            return JSONResponse(
                status_code=503,
                content={"error": "Database unavailable"},
            )

        payload = TelemetryResponse(
            instance_id=metadata.instance_id,
            az=metadata.az,
            cpu_percent=cpu_percent,
            memory_percent=memory_percent,
            db_status="connected",
            total_hits=total_hits,
            hits_by_instance=hits_by_instance,
            recent_logs=recent_logs,
        )
        return JSONResponse(status_code=200, content=payload.model_dump())

    @application.post("/api/chaos/cpu", response_model=ChaosResponse)
    def chaos_cpu(request: ChaosRequest) -> ChaosResponse:
        return chaos.start_cpu_stress(
            duration_seconds=request.duration_seconds,
            intensity=request.intensity,
        )

    assets_dir = resolved_static / "assets"
    if assets_dir.is_dir():
        application.mount(
            "/assets",
            StaticFiles(directory=str(assets_dir)),
            name="assets",
        )

    @application.get("/{full_path:path}", include_in_schema=False)
    def serve_spa(full_path: str) -> Response:
        if full_path.startswith("api/"):
            return JSONResponse(status_code=404, content={"error": "Not found"})
        index_file = resolved_static / "index.html"
        if index_file.is_file():
            return FileResponse(str(index_file))
        return JSONResponse(status_code=404, content={"error": "Frontend build not found"})

    return application


app = create_app()
