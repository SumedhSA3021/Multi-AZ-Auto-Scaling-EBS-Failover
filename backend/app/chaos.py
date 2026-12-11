import multiprocessing
import os
import threading
import time

from app.models import ChaosResponse

MIN_DURATION_SECONDS = 10
MAX_DURATION_SECONDS = 120
MIN_INTENSITY = 10
MAX_INTENSITY = 100


def clamp_chaos_params(duration_seconds: int, intensity: int) -> tuple[int, int]:
    clamped_duration = max(MIN_DURATION_SECONDS, min(MAX_DURATION_SECONDS, duration_seconds))
    clamped_intensity = max(MIN_INTENSITY, min(MAX_INTENSITY, intensity))
    return clamped_duration, clamped_intensity


def _burn_cpu_worker(duration_seconds: int, intensity: int) -> None:
    end_time = time.monotonic() + duration_seconds
    cycle_seconds = 0.1
    busy_seconds = cycle_seconds * (intensity / 100.0)
    sleep_seconds = max(0.0, cycle_seconds - busy_seconds)

    while time.monotonic() < end_time:
        busy_until = min(end_time, time.monotonic() + busy_seconds)
        accumulator = 0.0
        while time.monotonic() < busy_until:
            accumulator += 1.0001 * 0.9999
        if sleep_seconds > 0.0 and time.monotonic() < end_time:
            time.sleep(min(sleep_seconds, max(0.0, end_time - time.monotonic())))


class ChaosController:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._workers: list[multiprocessing.Process] = []
        self._active_duration = 0
        self._active_intensity = 0

    def _prune_finished(self) -> None:
        alive: list[multiprocessing.Process] = []
        for proc in self._workers:
            if proc.is_alive():
                alive.append(proc)
            else:
                proc.join(timeout=0.1)
        self._workers = alive

    def is_running(self) -> bool:
        with self._lock:
            self._prune_finished()
            return len(self._workers) > 0

    def start_cpu_stress(self, duration_seconds: int, intensity: int) -> ChaosResponse:
        clamped_duration, clamped_intensity = clamp_chaos_params(
            duration_seconds, intensity
        )
        with self._lock:
            self._prune_finished()
            if self._workers:
                return ChaosResponse(
                    status="already_running",
                    duration_seconds=self._active_duration,
                    intensity=self._active_intensity,
                )

            worker_count = max(1, os.cpu_count() or 1)
            new_workers: list[multiprocessing.Process] = []
            for _ in range(worker_count):
                proc = multiprocessing.Process(
                    target=_burn_cpu_worker,
                    args=(clamped_duration, clamped_intensity),
                    daemon=True,
                )
                proc.start()
                new_workers.append(proc)

            self._workers = new_workers
            self._active_duration = clamped_duration
            self._active_intensity = clamped_intensity

            return ChaosResponse(
                status="started",
                duration_seconds=clamped_duration,
                intensity=clamped_intensity,
            )

    def shutdown(self) -> None:
        with self._lock:
            for proc in self._workers:
                if proc.is_alive():
                    proc.terminate()
                proc.join(timeout=1.0)
            self._workers = []
