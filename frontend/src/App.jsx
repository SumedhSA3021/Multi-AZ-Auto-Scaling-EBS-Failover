import { useCallback, useEffect, useRef, useState } from 'react';
import { fetchTelemetry, triggerCpuChaos } from './api';
import TopBar from './components/TopBar';
import KpiStrip from './components/KpiStrip';
import NodeDistribution from './components/NodeDistribution';
import ChaosControl from './components/ChaosControl';
import RequestLogTable from './components/RequestLogTable';

export default function App() {
  const [telemetry, setTelemetry] = useState(null);
  const [autoPoll, setAutoPoll] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const abortControllerRef = useRef(null);

  const loadTelemetry = useCallback(async () => {
    if (abortControllerRef.current) {
      abortControllerRef.current.abort();
    }
    const controller = new AbortController();
    abortControllerRef.current = controller;

    setLoading(true);
    try {
      const data = await fetchTelemetry(controller.signal);
      if (abortControllerRef.current !== controller) return;
      setTelemetry(data);
      setError('');
    } catch (err) {
      if (err?.name === 'AbortError' || abortControllerRef.current !== controller) {
        return;
      }
      setError(err instanceof Error ? err.message : 'Unable to reach telemetry API');
    } finally {
      if (abortControllerRef.current === controller) {
        setLoading(false);
      }
    }
  }, []);

  useEffect(() => {
    loadTelemetry();
    return () => {
      if (abortControllerRef.current) {
        abortControllerRef.current.abort();
      }
    };
  }, [loadTelemetry]);

  useEffect(() => {
    if (!autoPoll) return undefined;
    const interval = window.setInterval(() => {
      loadTelemetry();
    }, 2000);
    return () => window.clearInterval(interval);
  }, [autoPoll, loadTelemetry]);

  const dbConnected = telemetry?.db_status === 'connected' && !error;

  return (
    <div className="min-h-screen bg-[#09090B] text-[#FAFAFA]">
      <TopBar
        dbConnected={dbConnected}
        autoPoll={autoPoll}
        onAutoPollChange={setAutoPoll}
        onRefresh={() => loadTelemetry()}
        loading={loading}
      />

      <main className="mx-auto max-w-7xl space-y-5 px-4 py-6 sm:px-6">
        {error && (
          <div
            role="alert"
            className="rounded border border-[#EF4444]/40 bg-[#111113] px-4 py-3 text-xs text-[#EF4444]"
          >
            {error}
          </div>
        )}

        <KpiStrip telemetry={telemetry} />

        <div className="grid grid-cols-1 gap-5 lg:grid-cols-12">
          <div className="lg:col-span-7">
            <NodeDistribution
              hitsByInstance={telemetry?.hits_by_instance}
              activeInstanceId={telemetry?.instance_id}
            />
          </div>
          <div className="lg:col-span-5">
            <ChaosControl onTriggerStress={triggerCpuChaos} />
          </div>
        </div>

        <RequestLogTable logs={telemetry?.recent_logs} />
      </main>
    </div>
  );
}
