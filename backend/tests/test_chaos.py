from unittest.mock import MagicMock, patch

from app.chaos import ChaosController, clamp_chaos_params


def test_clamp_chaos_params_enforces_bounds() -> None:
    assert clamp_chaos_params(5, 5) == (10, 10)
    assert clamp_chaos_params(60, 80) == (60, 80)
    assert clamp_chaos_params(999, 250) == (120, 100)


def test_chaos_controller_starts_non_blocking_workers() -> None:
    mock_proc = MagicMock()
    mock_proc.is_alive.return_value = True

    with (
        patch("app.chaos.multiprocessing.Process", return_value=mock_proc),
        patch("app.chaos.os.cpu_count", return_value=2),
    ):
        controller = ChaosController()
        result = controller.start_cpu_stress(duration_seconds=300, intensity=150)

        assert result.status == "started"
        assert result.duration_seconds == 120
        assert result.intensity == 100
        assert controller.is_running() is True
        assert mock_proc.start.call_count == 2

        controller.shutdown()
        assert mock_proc.terminate.call_count == 2


def test_chaos_controller_prevents_overlapping_runs() -> None:
    mock_proc = MagicMock()
    mock_proc.is_alive.return_value = True

    with (
        patch("app.chaos.multiprocessing.Process", return_value=mock_proc),
        patch("app.chaos.os.cpu_count", return_value=1),
    ):
        controller = ChaosController()
        first = controller.start_cpu_stress(duration_seconds=30, intensity=80)
        second = controller.start_cpu_stress(duration_seconds=60, intensity=90)

        assert first.status == "started"
        assert second.status == "already_running"
        assert mock_proc.start.call_count == 1
        controller.shutdown()
