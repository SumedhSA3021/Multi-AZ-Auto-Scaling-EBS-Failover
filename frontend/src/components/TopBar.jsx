import { RefreshCw } from 'lucide-react';

export default function TopBar({
  dbConnected,
  autoPoll,
  onAutoPollChange,
  onRefresh,
  loading,
}) {
  return (
    <header className="border-b border-[#27272A] bg-[#09090B]">
      <div className="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-4 px-4 py-3.5 sm:px-6">
        <div className="flex items-center gap-4">
          <div className="flex items-center gap-2.5">
            <span className="inline-block h-2.5 w-2.5 bg-[#FAFAFA]" aria-hidden="true" />
            <span className="text-sm font-semibold tracking-tight text-[#FAFAFA]">
              StrataPulse
            </span>
          </div>
          <span className="h-4 w-px bg-[#27272A]" aria-hidden="true" />
          <div className="flex items-center gap-2 text-xs text-[#A1A1AA]">
            <span
              className={`h-2 w-2 rounded-full ${
                dbConnected ? 'bg-[#10B981]' : 'bg-[#EF4444]'
              }`}
              aria-hidden="true"
            />
            <span className="mono-tabular text-[#FAFAFA]">
              {dbConnected ? 'PostgreSQL · Connected' : 'PostgreSQL · Disconnected'}
            </span>
          </div>
        </div>

        <div className="flex items-center gap-3">
          <div
            className="inline-flex rounded border border-[#27272A] bg-[#111113] p-0.5 text-xs"
            role="group"
            aria-label="Auto-Poll interval"
          >
            <button
              type="button"
              onClick={() => onAutoPollChange(false)}
              className={`rounded-sm px-2.5 py-1 font-medium transition-colors ${
                !autoPoll
                  ? 'bg-[#27272A] text-[#FAFAFA]'
                  : 'text-[#A1A1AA] hover:text-[#FAFAFA]'
              }`}
            >
              Paused
            </button>
            <button
              type="button"
              onClick={() => onAutoPollChange(true)}
              className={`mono-tabular rounded-sm px-2.5 py-1 font-medium transition-colors ${
                autoPoll
                  ? 'bg-[#27272A] text-[#FAFAFA]'
                  : 'text-[#A1A1AA] hover:text-[#FAFAFA]'
              }`}
            >
              2s
            </button>
          </div>

          <button
            type="button"
            onClick={onRefresh}
            disabled={loading}
            className="inline-flex items-center gap-1.5 rounded border border-[#27272A] bg-[#111113] px-3 py-1.5 text-xs font-medium text-[#FAFAFA] transition-colors hover:border-[#3F3F46] hover:bg-[#18181B] disabled:opacity-50"
          >
            <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} />
            <span>Refresh</span>
          </button>
        </div>
      </div>
    </header>
  );
}
