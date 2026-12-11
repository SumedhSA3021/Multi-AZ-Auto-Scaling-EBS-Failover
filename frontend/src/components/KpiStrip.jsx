function getMetricBarColor(percent) {
  if (percent >= 80) return 'bg-[#EF4444]';
  if (percent >= 50) return 'bg-[#F59E0B]';
  return 'bg-[#10B981]';
}

function getMetricTextColor(percent) {
  if (percent >= 80) return 'text-[#EF4444]';
  if (percent >= 50) return 'text-[#F59E0B]';
  return 'text-[#FAFAFA]';
}

export default function KpiStrip({ telemetry }) {
  const instanceId = telemetry?.instance_id ?? '—';
  const az = telemetry?.az ?? '—';
  const cpuPercent = telemetry?.cpu_percent ?? 0;
  const memoryPercent = telemetry?.memory_percent ?? 0;
  const totalHits = telemetry?.total_hits ?? 0;

  const cpuWidth = Math.min(100, Math.max(0, cpuPercent));
  const memWidth = Math.min(100, Math.max(0, memoryPercent));

  return (
    <section
      aria-label="Key telemetry metrics"
      className="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4"
    >
      <div className="rounded border border-[#27272A] bg-[#111113] p-4">
        <div className="text-xs font-medium text-[#A1A1AA]">Active Node</div>
        <div className="mono-tabular mt-2 truncate text-base font-semibold text-[#FAFAFA]">
          {instanceId}
        </div>
        <div className="mt-2.5 flex items-center gap-2">
          <span className="mono-tabular inline-block rounded border border-[#27272A] bg-[#09090B] px-2 py-0.5 text-[11px] text-[#A1A1AA]">
            {az}
          </span>
        </div>
      </div>

      <div className="rounded border border-[#27272A] bg-[#111113] p-4">
        <div className="flex items-center justify-between text-xs font-medium text-[#A1A1AA]">
          <span>CPU Utilization</span>
          <span className="mono-tabular text-[11px] text-[#A1A1AA]">50% ASG</span>
        </div>
        <div
          className={`mono-tabular mt-2 text-2xl font-semibold ${getMetricTextColor(
            cpuPercent,
          )}`}
        >
          {cpuPercent.toFixed(1)}%
        </div>
        <div className="relative mt-3 h-1.5 w-full rounded-sm bg-[#27272A]">
          <div
            className={`h-full rounded-sm transition-all duration-200 ${getMetricBarColor(
              cpuPercent,
            )}`}
            style={{ width: `${cpuWidth}%` }}
          />
          <div
            className="absolute -top-1 h-3.5 w-0.5 bg-[#FAFAFA]"
            style={{ left: '50%' }}
            title="50% Auto Scaling target threshold"
          />
        </div>
      </div>

      <div className="rounded border border-[#27272A] bg-[#111113] p-4">
        <div className="text-xs font-medium text-[#A1A1AA]">Memory Usage</div>
        <div
          className={`mono-tabular mt-2 text-2xl font-semibold ${getMetricTextColor(
            memoryPercent,
          )}`}
        >
          {memoryPercent.toFixed(1)}%
        </div>
        <div className="mt-3 h-1.5 w-full rounded-sm bg-[#27272A]">
          <div
            className={`h-full rounded-sm transition-all duration-200 ${getMetricBarColor(
              memoryPercent,
            )}`}
            style={{ width: `${memWidth}%` }}
          />
        </div>
      </div>

      <div className="rounded border border-[#27272A] bg-[#111113] p-4">
        <div className="text-xs font-medium text-[#A1A1AA]">Persistent Requests</div>
        <div className="mono-tabular mt-2 text-2xl font-semibold text-[#FAFAFA]">
          {totalHits.toLocaleString()}
        </div>
        <div className="mt-2.5 text-[11px] text-[#A1A1AA]">
          EBS-backed PostgreSQL
        </div>
      </div>
    </section>
  );
}
