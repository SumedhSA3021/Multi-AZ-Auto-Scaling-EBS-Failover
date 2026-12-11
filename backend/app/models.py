from pydantic import BaseModel, ConfigDict, Field


class NodeMetadata(BaseModel):
    model_config = ConfigDict(frozen=True)

    instance_id: str
    az: str
    local_ipv4: str


class HealthResponse(BaseModel):
    model_config = ConfigDict(frozen=True)

    status: str
    db: str


class InstanceHit(BaseModel):
    model_config = ConfigDict(frozen=True)

    instance_id: str
    count: int
    share_percent: float


class RequestLogEntry(BaseModel):
    model_config = ConfigDict(frozen=True)

    id: int
    instance_id: str
    az: str
    cpu_percent: float
    created_at: str


class TelemetryResponse(BaseModel):
    model_config = ConfigDict(frozen=True)

    instance_id: str
    az: str
    cpu_percent: float
    memory_percent: float
    db_status: str
    total_hits: int
    hits_by_instance: list[InstanceHit]
    recent_logs: list[RequestLogEntry]


class ChaosRequest(BaseModel):
    model_config = ConfigDict(frozen=True)

    duration_seconds: int = Field(default=60)
    intensity: int = Field(default=80)


class ChaosResponse(BaseModel):
    model_config = ConfigDict(frozen=True)

    status: str
    duration_seconds: int
    intensity: int
