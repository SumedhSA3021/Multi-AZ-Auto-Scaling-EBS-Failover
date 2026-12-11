import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import App from '../App';

const MOCK_TELEMETRY = {
  instance_id: 'i-0abc123456789def0',
  az: 'ap-southeast-2a',
  cpu_percent: 32.4,
  memory_percent: 48.7,
  db_status: 'connected',
  total_hits: 142,
  hits_by_instance: [
    { instance_id: 'i-0abc123456789def0', count: 100, share_percent: 70.4 },
    { instance_id: 'i-0def987654321abc0', count: 42, share_percent: 29.6 },
  ],
  recent_logs: [
    {
      id: 142,
      instance_id: 'i-0abc123456789def0',
      az: 'ap-southeast-2a',
      cpu_percent: 32.4,
      created_at: '2026-12-09T06:05:00Z',
    },
  ],
};

describe('StrataPulse Console', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it('renders telemetry metrics, node distribution, and recent logs', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue({
      ok: true,
      json: async () => MOCK_TELEMETRY,
    });

    render(<App />);

    await waitFor(() => {
      expect(screen.getByText('StrataPulse')).toBeInTheDocument();
      expect(screen.getByText('PostgreSQL · Connected')).toBeInTheDocument();
      expect(screen.getAllByText('i-0abc123456789def0').length).toBeGreaterThan(0);
      expect(screen.getByText('142')).toBeInTheDocument();
      expect(screen.getByText('70.4%')).toBeInTheDocument();
      expect(screen.getByText('50% ASG')).toBeInTheDocument();
    });
  });

  it('triggers CPU stress test with selected duration', async () => {
    const fetchMock = vi.spyOn(globalThis, 'fetch').mockImplementation(async (url) => {
      if (String(url).includes('/api/chaos/cpu')) {
        return {
          ok: true,
          json: async () => ({ status: 'started', duration_seconds: 90, intensity: 80 }),
        };
      }
      return {
        ok: true,
        json: async () => MOCK_TELEMETRY,
      };
    });

    const user = userEvent.setup();
    render(<App />);

    await waitFor(() => {
      expect(screen.getByText('Run CPU Stress Test')).toBeInTheDocument();
    });

    await user.click(screen.getByRole('button', { name: '90s' }));
    await user.click(screen.getByRole('button', { name: 'Run CPU Stress Test' }));

    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        '/api/chaos/cpu',
        expect.objectContaining({
          method: 'POST',
          body: JSON.stringify({ duration_seconds: 90, intensity: 80 }),
        }),
      );
    });
  });
});
