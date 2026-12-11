export async function fetchTelemetry(signal) {
  const response = await fetch('/api/telemetry', {
    method: 'GET',
    headers: { Accept: 'application/json' },
    signal,
  });
  if (!response.ok) {
    throw new Error(`Telemetry request failed (${response.status})`);
  }
  return response.json();
}

export async function triggerCpuChaos(durationSeconds, intensity = 80) {
  const response = await fetch('/api/chaos/cpu', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: JSON.stringify({
      duration_seconds: durationSeconds,
      intensity,
    }),
  });
  if (!response.ok) {
    throw new Error(`Chaos request failed (${response.status})`);
  }
  return response.json();
}
