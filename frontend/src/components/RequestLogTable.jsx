function getCpuCellColor(cpu) {
  if (cpu >= 80) return 'text-[#EF4444]';
  if (cpu >= 50) return 'text-[#F59E0B]';
  return 'text-[#10B981]';
}

export default function RequestLogTable({ logs }) {
  const entries = logs ?? [];

  return (
    <section className="rounded border border-[#27272A] bg-[#111113] p-5">
      <div className="flex items-center justify-between border-b border-[#27272A] pb-3">
        <div>
          <h2 className="text-sm font-semibold text-[#FAFAFA]">
            Recent Request Log
          </h2>
          <p className="mt-0.5 text-xs text-[#A1A1AA]">
            Latest 10 telemetry writes persisted to PostgreSQL on secondary EBS
          </p>
        </div>
        <span className="mono-tabular text-xs text-[#A1A1AA]">
          LIMIT 10
        </span>
      </div>

      <div className="mt-3 overflow-x-auto">
        <table className="w-full text-left text-xs">
          <thead>
            <tr className="border-b border-[#27272A] text-[#A1A1AA]">
              <th className="py-2.5 pr-4 font-medium">Timestamp</th>
              <th className="py-2.5 pr-4 font-medium">Instance ID</th>
              <th className="py-2.5 pr-4 font-medium">Availability Zone</th>
              <th className="py-2.5 text-right font-medium">CPU %</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-[#27272A]">
            {entries.length === 0 ? (
              <tr>
                <td colSpan={4} className="py-8 text-center text-[#A1A1AA]">
                  No persisted request logs yet.
                </td>
              </tr>
            ) : (
              entries.map((entry) => (
                <tr key={entry.id} className="hover:bg-[#18181B]">
                  <td className="mono-tabular py-2.5 pr-4 text-[#A1A1AA]">
                    {entry.created_at}
                  </td>
                  <td className="mono-tabular py-2.5 pr-4 text-[#FAFAFA]">
                    {entry.instance_id}
                  </td>
                  <td className="mono-tabular py-2.5 pr-4 text-[#A1A1AA]">
                    {entry.az}
                  </td>
                  <td
                    className={`mono-tabular py-2.5 text-right font-medium ${getCpuCellColor(
                      entry.cpu_percent,
                    )}`}
                  >
                    {entry.cpu_percent.toFixed(1)}%
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>
    </section>
  );
}
