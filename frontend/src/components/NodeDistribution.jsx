import {
  BarChart,
  Bar,
  XAxis,
  YAxis,
  Tooltip,
  ResponsiveContainer,
  Cell,
} from 'recharts';

export default function NodeDistribution({ hitsByInstance, activeInstanceId }) {
  const rows = hitsByInstance ?? [];

  return (
    <section className="rounded border border-[#27272A] bg-[#111113] p-5">
      <div className="flex items-center justify-between border-b border-[#27272A] pb-3">
        <div>
          <h2 className="text-sm font-semibold text-[#FAFAFA]">
            Traffic Distribution by Node
          </h2>
          <p className="mt-0.5 text-xs text-[#A1A1AA]">
            Cumulative request share routed across Auto Scaling instances
          </p>
        </div>
        <span className="mono-tabular text-xs text-[#A1A1AA]">
          {rows.length} {rows.length === 1 ? 'node' : 'nodes'}
        </span>
      </div>

      {rows.length === 0 ? (
        <div className="py-12 text-center text-xs text-[#A1A1AA]">
          Waiting for telemetry samples.
        </div>
      ) : (
        <>
          <div className="mt-4 h-48 w-full">
            <ResponsiveContainer width="100%" height="100%">
              <BarChart
                data={rows}
                layout="vertical"
                margin={{ top: 4, right: 16, left: 4, bottom: 4 }}
              >
                <XAxis
                  type="number"
                  domain={[0, 100]}
                  tick={{ fill: '#A1A1AA', fontSize: 11, fontFamily: 'JetBrains Mono' }}
                  axisLine={{ stroke: '#27272A' }}
                  tickLine={false}
                  tickFormatter={(value) => `${value}%`}
                />
                <YAxis
                  type="category"
                  dataKey="instance_id"
                  width={150}
                  tick={{ fill: '#FAFAFA', fontSize: 11, fontFamily: 'JetBrains Mono' }}
                  axisLine={{ stroke: '#27272A' }}
                  tickLine={false}
                />
                <Tooltip
                  cursor={{ fill: '#18181B' }}
                  contentStyle={{
                    backgroundColor: '#09090B',
                    border: '1px solid #27272A',
                    borderRadius: '4px',
                    fontSize: '12px',
                    fontFamily: 'JetBrains Mono',
                    color: '#FAFAFA',
                  }}
                  formatter={(value) => [`${value}%`, 'Share']}
                />
                <Bar dataKey="share_percent" barSize={16} radius={[0, 2, 2, 0]}>
                  {rows.map((entry) => (
                    <Cell
                      key={entry.instance_id}
                      fill={
                        entry.instance_id === activeInstanceId
                          ? '#10B981'
                          : '#52525B'
                      }
                    />
                  ))}
                </Bar>
              </BarChart>
            </ResponsiveContainer>
          </div>

          <div className="mt-4 overflow-x-auto border-t border-[#27272A] pt-3">
            <table className="w-full text-left text-xs">
              <thead>
                <tr className="text-[#A1A1AA]">
                  <th className="pb-2 font-medium">Instance ID</th>
                  <th className="pb-2 text-right font-medium">Hits</th>
                  <th className="pb-2 text-right font-medium">Share</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-[#27272A]">
                {rows.map((row) => (
                  <tr key={row.instance_id}>
                    <td className="mono-tabular py-2 text-[#FAFAFA]">
                      <span className="inline-flex items-center gap-2">
                        <span
                          className={`h-1.5 w-1.5 rounded-full ${
                            row.instance_id === activeInstanceId
                              ? 'bg-[#10B981]'
                              : 'bg-[#52525B]'
                          }`}
                        />
                        {row.instance_id}
                      </span>
                    </td>
                    <td className="mono-tabular py-2 text-right text-[#FAFAFA]">
                      {row.count.toLocaleString()}
                    </td>
                    <td className="mono-tabular py-2 text-right text-[#A1A1AA]">
                      {row.share_percent.toFixed(1)}%
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </section>
  );
}
