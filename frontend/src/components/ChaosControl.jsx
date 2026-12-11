import { useEffect, useState } from 'react';

const DURATION_OPTIONS = [30, 60, 90];

export default function ChaosControl({ onTriggerStress }) {
  const [duration, setDuration] = useState(60);
  const [remainingSeconds, setRemainingSeconds] = useState(0);
  const [submitting, setSubmitting] = useState(false);
  const [statusMessage, setStatusMessage] = useState('');
  const [errorMessage, setErrorMessage] = useState('');

  useEffect(() => {
    if (remainingSeconds <= 0) return undefined;
    const timer = window.setInterval(() => {
      setRemainingSeconds((prev) => (prev <= 1 ? 0 : prev - 1));
    }, 1000);
    return () => window.clearInterval(timer);
  }, [remainingSeconds > 0]);

  async function handleStart() {
    setSubmitting(true);
    setErrorMessage('');
    setStatusMessage('');
    try {
      const response = await onTriggerStress(duration, 80);
      const activeDuration = response?.duration_seconds ?? duration;
      setRemainingSeconds(activeDuration);
      setStatusMessage(
        response?.status === 'already_running'
          ? `Stress worker already active (${activeDuration}s target)`
          : `CPU stress dispatched for ${activeDuration}s at 80% intensity`,
      );
    } catch (err) {
      setErrorMessage(err instanceof Error ? err.message : 'Failed to start stress test');
    } finally {
      setSubmitting(false);
    }
  }

  const isRunning = remainingSeconds > 0;
  const progressPercent = isRunning
    ? Math.max(0, Math.min(100, ((duration - remainingSeconds) / duration) * 100))
    : 0;

  return (
    <section className="flex flex-col justify-between rounded border border-[#27272A] bg-[#111113] p-5">
      <div>
        <div className="border-b border-[#27272A] pb-3">
          <h2 className="text-sm font-semibold text-[#FAFAFA]">
            Elasticity Chaos Control
          </h2>
          <p className="mt-0.5 text-xs text-[#A1A1AA]">
            Saturate node CPU above 50% to trigger CloudWatch Auto Scaling
          </p>
        </div>

        <div className="mt-5">
          <label className="block text-xs font-medium text-[#A1A1AA]">
            Stress Duration
          </label>
          <div
            className="mt-2 grid grid-cols-3 gap-2"
            role="group"
            aria-label="Stress duration options"
          >
            {DURATION_OPTIONS.map((seconds) => (
              <button
                key={seconds}
                type="button"
                disabled={isRunning || submitting}
                onClick={() => setDuration(seconds)}
                className={`mono-tabular rounded border px-3 py-2 text-xs font-medium transition-colors disabled:opacity-50 ${
                  duration === seconds
                    ? 'border-[#FAFAFA] bg-[#18181B] text-[#FAFAFA]'
                    : 'border-[#27272A] bg-[#09090B] text-[#A1A1AA] hover:border-[#3F3F46] hover:text-[#FAFAFA]'
                }`}
              >
                {seconds}s
              </button>
            ))}
          </div>
        </div>

        <div className="mt-5">
          <button
            type="button"
            onClick={handleStart}
            disabled={isRunning || submitting}
            className="w-full rounded bg-[#FAFAFA] px-4 py-2.5 text-xs font-semibold text-[#09090B] transition-colors hover:bg-[#E4E4E7] disabled:cursor-not-allowed disabled:bg-[#27272A] disabled:text-[#A1A1AA]"
          >
            {submitting
              ? 'Dispatching...'
              : isRunning
                ? `Stress Running (${remainingSeconds}s)`
                : 'Run CPU Stress Test'}
          </button>
        </div>

        {isRunning && (
          <div className="mt-4 rounded border border-[#27272A] bg-[#09090B] p-3">
            <div className="flex items-center justify-between text-xs">
              <span className="font-medium text-[#F59E0B]">Load Active</span>
              <span className="mono-tabular text-[#FAFAFA]">
                {remainingSeconds}s remaining
              </span>
            </div>
            <div className="mt-2 h-1.5 w-full rounded-sm bg-[#27272A]">
              <div
                className="h-full rounded-sm bg-[#F59E0B] transition-all duration-300"
                style={{ width: `${progressPercent}%` }}
              />
            </div>
          </div>
        )}

        {statusMessage && !errorMessage && (
          <p className="mono-tabular mt-4 text-xs text-[#A1A1AA]">
            {statusMessage}
          </p>
        )}

        {errorMessage && (
          <p className="mt-4 text-xs text-[#EF4444]" role="alert">
            {errorMessage}
          </p>
        )}
      </div>

      <div className="mt-6 border-t border-[#27272A] pt-3 text-[11px] text-[#A1A1AA]">
        Target Tracking Policy: 50% ASG Average CPU · Scale 1 to 3 nodes
      </div>
    </section>
  );
}
