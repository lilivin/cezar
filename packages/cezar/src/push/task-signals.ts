import type { RunRecord, RunStore } from '../runs/store.ts';
import { phoneTaskKind, type PhoneTaskSignal } from './phone-latest.ts';

/**
 * A phone signal for every top-level run that enters review, failed or a wait on the user (spec
 * 2026-12-25-phone-reply-from-notification § 1). One listener per project run store. The baseline is
 * taken at attach, so runs loaded from disk at boot raise nothing: once per transition, never a replay.
 */
export interface TaskSignalWatch {
  /** Async because the boot project's id resolves late. */
  projectId: () => string | Promise<string>;
  store: RunStore;
  signal: (signal: PhoneTaskSignal) => void;
  now?: () => number;
}

/** Returns the unsubscribe. */
export function watchTaskSignals(watch: TaskSignalWatch): () => void {
  const now = watch.now ?? Date.now;
  const seen = new Map(watch.store.listRuns().map((run) => [run.id, phoneTaskKind(run)] as const));
  const onRun = (run: RunRecord) => {
    const kind = phoneTaskKind(run);
    const before = seen.get(run.id);
    seen.set(run.id, kind);
    if (kind === undefined || kind === before) return;
    const signal = { kind, runId: run.id, status: run.status, at: new Date(now()).toISOString() };
    void Promise.resolve(watch.projectId())
      .then((projectId) => watch.signal({ ...signal, projectId }))
      .catch(() => undefined);
  };
  const onDeleted = (runId: string) => { seen.delete(runId); };
  watch.store.on('run', onRun);
  watch.store.on('deleted', onDeleted);
  return () => {
    watch.store.off('run', onRun);
    watch.store.off('deleted', onDeleted);
  };
}
