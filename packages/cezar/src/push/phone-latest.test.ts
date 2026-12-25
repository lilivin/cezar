import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { phoneLatestResponseSchema } from '@open-mercato/cezar-contract';
import type { RunRecord } from '../runs/store.ts';
import { PHONE_LATEST_MAX, PhoneLatestLog, lastAgentText, phoneLatestItems, phoneSummary, phoneTitle, type PhoneTaskSignal } from './phone-latest.ts';

const NOW = Date.parse('2026-12-25T10:00:00.000Z');
const at = (minutesAgo: number) => new Date(NOW - minutesAgo * 60_000).toISOString();
const signal = (runId: string, minutesAgo: number, over: Partial<PhoneTaskSignal> = {}): PhoneTaskSignal =>
  ({ kind: 'review', projectId: 'p', runId, status: 'review', at: at(minutesAgo), ...over });
const run = (id: string, over: Partial<RunRecord> = {}): RunRecord =>
  ({ id, title: `Task ${id}`, task: `do ${id}`, status: 'review', archived: false, ...over }) as RunRecord;

describe('phoneSummary', () => {
  it('strips code fences, markdown and CEZ markers, and collapses whitespace', () => {
    const text = [
      '## Done',
      '',
      'Rendered **10 loops** in `out/` — see [the folder](https://example.test/x).',
      '```bash',
      'npm run render',
      '```',
      '- waiting for _your_ review.',
      'CEZ:PR=12',
      'CEZ:DONE',
    ].join('\n');
    expect(phoneSummary(text)).toBe('Done Rendered 10 loops in out/ — see the folder. waiting for your review.');
  });

  it('cuts at the last sentence end within 240 characters', () => {
    const first = `${'a'.repeat(150)}.`;
    const summary = phoneSummary(`${first} ${'b'.repeat(120)}. More.`);
    expect(summary).toBe(first);
    expect(summary.length).toBeLessThanOrEqual(240);
  });

  it('falls back to a word boundary with an ellipsis when no sentence ends in time', () => {
    const summary = phoneSummary(Array.from({ length: 80 }, () => 'word').join(' '));
    expect(summary.length).toBeLessThanOrEqual(240);
    expect(summary.endsWith('word…')).toBe(true);
  });

  it('is empty for nothing', () => {
    expect(phoneSummary(undefined)).toBe('');
    expect(phoneSummary('CEZ:DONE')).toBe('');
  });
});

describe('phoneTitle', () => {
  it('uses the title, else the first non-empty task line, at most 80 characters', () => {
    expect(phoneTitle({ title: 'Ten intro loops', task: 'x' })).toBe('Ten intro loops');
    expect(phoneTitle({ title: '', task: '\n  Render the intro\nmore' })).toBe('Render the intro');
    const long = phoneTitle({ title: 'x'.repeat(200), task: '' });
    expect(long).toHaveLength(80);
  });
});

describe('PhoneLatestLog', () => {
  it('keeps the last hour per device, newest first, one entry per run', () => {
    const log = new PhoneLatestLog();
    log.record(['phone'], signal('old', 61));
    log.record(['phone'], signal('a', 30));
    log.record(['phone', 'other'], signal('b', 20));
    log.record(['phone'], signal('a', 10, { kind: 'failed', status: 'failed' }));
    expect(log.list('phone', NOW).map((entry) => `${entry.runId}:${entry.kind}`)).toEqual(['a:failed', 'b:review']);
    expect(log.list('other', NOW).map((entry) => entry.runId)).toEqual(['b']);
    expect(log.list('nobody', NOW)).toEqual([]);
  });
});

describe('phoneLatestItems', () => {
  let dataDir: string | undefined;
  afterEach(() => { if (dataDir) rmSync(dataDir, { recursive: true, force: true }); dataDir = undefined; });

  it('keeps only runs that still exist and are still in that state, capped at five, in the spec shape', () => {
    dataDir = mkdtempSync(join(tmpdir(), 'cez-phone-latest-'));
    mkdirSync(join(dataDir, 'runs'));
    writeFileSync(join(dataDir, 'runs', 'r1.ndjson'), [
      JSON.stringify({ seq: 1, ts: at(5), type: 'text', text: 'Older message.' }),
      JSON.stringify({ seq: 2, ts: at(4), type: 'text', text: 'Rendered 10 loops, waiting for review.\nCEZ:DONE' }),
      JSON.stringify({ seq: 3, ts: at(4), type: 'tool', name: 'Bash' }),
    ].join('\n'));
    const runs = new Map<string, RunRecord>([
      ['r1', run('r1')],
      ['moved', run('moved', { status: 'running' })],
      ['ask', run('ask', {
        status: 'waiting',
        asks: [
          { requestId: 'q0', askedAt: at(9), questions: [{ header: 'Old', question: 'Closed one?', multiSelect: false, options: [] }], closed: { reason: 'answered', at: at(8) } },
          { requestId: 'q1', askedAt: at(8), questions: [{ header: 'Pick', question: 'Which **runner** should I use?', multiSelect: false, options: [] }] },
        ],
      } as unknown as Partial<RunRecord>)],
      ...['c1', 'c2', 'c3', 'c4', 'c5'].map((id) => [id, run(id)] as const),
    ]);
    const signals = [
      signal('r1', 1), signal('gone', 2), signal('moved', 3), signal('ask', 4, { kind: 'question', status: 'waiting' }),
      signal('c1', 5), signal('c2', 6), signal('c3', 7), signal('c4', 8), signal('c5', 9),
    ];
    const items = phoneLatestItems(signals, (projectId) => projectId === 'p'
      ? { workspace: 'Animations', dataDir, run: (id) => runs.get(id) }
      : undefined);
    expect(items).toHaveLength(PHONE_LATEST_MAX);
    expect(items.map((item) => item.runId)).toEqual(['r1', 'ask', 'c1', 'c2', 'c3']);
    expect(items[0]).toEqual({
      id: `r1:review:${at(1)}`, kind: 'review', projectId: 'p', runId: 'r1', workspace: 'Animations',
      title: 'Task r1', summary: 'Rendered 10 loops, waiting for review.', at: at(1),
    });
    expect(items[1]?.summary).toBe('Which runner should I use?');
    expect(items[2]?.summary).toBe('');
    expect(phoneLatestResponseSchema.parse({ items })).toEqual({ items });
  });

  it('reads nothing from a run with no event file', () => {
    expect(lastAgentText(join(tmpdir(), 'no-such-dir-for-cez'), 'r')).toBeUndefined();
  });
});
