import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { RunStore, type RunRecord } from '../runs/store.ts';
import type { PhoneTaskSignal } from './phone-latest.ts';
import { watchTaskSignals } from './task-signals.ts';

const NOW = Date.parse('2026-12-25T10:00:00.000Z');

describe('watchTaskSignals (spec 2026-12-25-phone-reply-from-notification § 1)', () => {
  let dir: string;
  let store: RunStore;
  let signals: PhoneTaskSignal[];
  let stop: (() => void) | undefined;

  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'cez-task-signals-'));
    store = RunStore.open(dir);
    signals = [];
  });
  afterEach(() => {
    stop?.();
    stop = undefined;
    store.flush();
    rmSync(dir, { recursive: true, force: true });
  });

  const make = (title = 'Ten intro loops') => store.createRun({ title, workflow: 'quick-task', task: title, steps: [] });
  const watch = () => { stop = watchTaskSignals({ projectId: async () => 'animations', store, signal: (signal) => signals.push(signal), now: () => NOW }); };

  it('raises exactly one signal with its subject when a top-level run enters review', async () => {
    const run = make();
    watch();
    store.updateRun(run.id, { status: 'running' });
    store.updateRun(run.id, { status: 'review' });
    store.updateRun(run.id, { title: 'Renamed while in review' });
    await vi.waitFor(() => expect(signals).toHaveLength(1));
    await new Promise((resolve) => setImmediate(resolve));
    expect(signals).toEqual([{ kind: 'review', projectId: 'animations', runId: run.id, status: 'review', at: new Date(NOW).toISOString() }]);
  });

  it('maps failed to failed and waiting to question, once per transition', async () => {
    const run = make();
    watch();
    store.updateRun(run.id, { status: 'waiting' });
    store.updateRun(run.id, { status: 'running' });
    store.updateRun(run.id, { status: 'failed' });
    await vi.waitFor(() => expect(signals.map((signal) => signal.kind)).toEqual(['question', 'failed']));
  });

  it('raises nothing for a dispatched child, for done or cancelled, or for an archived run', async () => {
    const child = make('child');
    store.updateRun(child.id, { dispatch: { parentRunId: 'parent', rootRunId: 'parent' } as unknown as RunRecord['dispatch'] });
    const done = make('done');
    const cancelled = make('cancelled');
    watch();
    store.updateRun(child.id, { status: 'review' });
    store.updateRun(done.id, { status: 'done' });
    store.updateRun(cancelled.id, { status: 'cancelled' });
    const archived = make('archived');
    store.updateRun(archived.id, { archived: true });
    store.updateRun(archived.id, { status: 'failed' });
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(signals).toEqual([]);
  });

  it('never replays a run that was already settled when it attached (a restart)', async () => {
    const run = make();
    store.updateRun(run.id, { status: 'review' });
    store.flush();
    const reopened = RunStore.open(dir);
    stop = watchTaskSignals({ projectId: () => 'animations', store: reopened, signal: (signal) => signals.push(signal) });
    reopened.updateRun(run.id, { title: 'touched after boot' });
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(signals).toEqual([]);
    reopened.flush();
  });
});
