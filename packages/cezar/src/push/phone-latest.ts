import { closeSync, fstatSync, openSync, readSync } from 'node:fs';
import { join } from 'node:path';
import type { PhoneLatestItem } from '@open-mercato/cezar-contract';
import type { RunRecord, RunStatus } from '../runs/store.ts';

/**
 * What a phone's notification extension reads to name a task (spec 2026-12-25-phone-reply-from-notification
 * § 2): an in-memory ring per device, so a restart empties it and the phone falls back to its own naming.
 */

export type PhoneTaskKind = PhoneLatestItem['kind'];

export interface PhoneTaskSignal {
  kind: PhoneTaskKind;
  projectId: string;
  runId: string;
  /** The status the run entered; an item stays listed only while the run is still in it. */
  status: RunStatus;
  /** ISO time of the transition. */
  at: string;
}

export const PHONE_LATEST_WINDOW_MS = 3_600_000;
export const PHONE_LATEST_MAX = 5;
/** Per device; enough for an hour of a busy workspace, a fixed bound on memory either way. */
const RING_SIZE = 32;
const TITLE_MAX = 80;
const SUMMARY_MAX = 240;
const TAIL_BYTES = 256 * 1024;

export class PhoneLatestLog {
  private rings = new Map<string, PhoneTaskSignal[]>();

  record(deviceIds: readonly string[], signal: PhoneTaskSignal): void {
    for (const deviceId of deviceIds) {
      const ring = this.rings.get(deviceId) ?? [];
      ring.push(signal);
      if (ring.length > RING_SIZE) ring.splice(0, ring.length - RING_SIZE);
      this.rings.set(deviceId, ring);
    }
  }

  forget(deviceId: string): void {
    this.rings.delete(deviceId);
  }

  /** The last hour, newest first, one entry per run (its newest transition). */
  list(deviceId: string, now: number): PhoneTaskSignal[] {
    const seen = new Set<string>();
    const out: PhoneTaskSignal[] = [];
    for (const signal of [...(this.rings.get(deviceId) ?? [])].reverse()) {
      if (now - Date.parse(signal.at) > PHONE_LATEST_WINDOW_MS) continue;
      const key = `${signal.projectId}/${signal.runId}`;
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(signal);
    }
    return out;
  }
}

/** The kind a run's status asks the phone about, or none. `done` and `cancelled` were the user's own doing. */
export function phoneTaskKind(run: Pick<RunRecord, 'status' | 'archived' | 'dispatch'>): PhoneTaskKind | undefined {
  // A dispatched child reports to its parent, never to the human.
  if (run.archived || run.dispatch?.parentRunId) return undefined;
  if (run.status === 'review') return 'review';
  if (run.status === 'failed') return 'failed';
  if (run.status === 'waiting') return 'question';
  return undefined;
}

const cutAt = (text: string, max: number): string => {
  if (text.length <= max) return text;
  const window = text.slice(0, max);
  let end = -1;
  for (const match of window.matchAll(/[.!?…](?=\s|$)/g)) end = match.index + 1;
  if (end > 0) return window.slice(0, end);
  const space = window.lastIndexOf(' ', max - 1);
  return `${window.slice(0, space > 0 ? space : max - 1).trimEnd()}…`;
};

/** Markdown and markers out, whitespace collapsed, cut at the last sentence end that fits. No model call. */
export function phoneSummary(text: string | undefined, max = SUMMARY_MAX): string {
  if (!text) return '';
  const plain = text
    .replace(/```[\s\S]*?(?:```|$)/g, ' ')
    .replace(/~~~[\s\S]*?(?:~~~|$)/g, ' ')
    .split('\n')
    .filter((line) => !/^\s*CEZ:/.test(line))
    .map((line) => line
      .replace(/^\s{0,3}#{1,6}\s+/, '')
      .replace(/^\s*>+\s?/, '')
      .replace(/^\s*(?:[-*+]|\d+[.)])\s+/, '')
      .replace(/^\s*(?:[-*_]\s*){3,}$/, '')
      .replace(/^\s*\|?(?:\s*:?-+:?\s*\|)+\s*:?-*:?\s*$/, '')
      .replace(/\|/g, ' '))
    .join('\n')
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/`([^`]*)`/g, '$1')
    .replace(/(\*\*|__)(.+?)\1/g, '$2')
    .replace(/(^|[\s(])[*_]([^*_\s][^*_]*?)[*_](?=[\s).,!?:;]|$)/g, '$1$2')
    .replace(/~~(.+?)~~/g, '$1')
    .replace(/<\/?[a-z][^>]*>/gi, '')
    .replace(/\s+/g, ' ')
    .trim();
  return cutAt(plain, max);
}

export function phoneTitle(run: Pick<RunRecord, 'title' | 'task'>): string {
  const title = run.title?.trim() || (run.task ?? '').split('\n').map((line) => line.trim()).find(Boolean) || 'Task';
  return title.length <= TITLE_MAX ? title : `${title.slice(0, TITLE_MAX - 1).trimEnd()}…`;
}

/** The newest open `CEZ:ASK` question's text, when the run has one. */
export function openAskQuestion(run: Pick<RunRecord, 'asks'>): string | undefined {
  const open = (run.asks ?? []).filter((ask) => !ask.closed && !ask.stale).at(-1);
  return open?.questions[0]?.question;
}

/** The end of a run's agent text, off its event file. Best effort: a run may have none. */
export function lastAgentText(dataDir: string, runId: string): string | undefined {
  let fd: number;
  try {
    fd = openSync(join(dataDir, 'runs', `${runId}.ndjson`), 'r');
  } catch {
    return undefined;
  }
  try {
    const { size } = fstatSync(fd);
    const length = Math.min(size, TAIL_BYTES);
    const buffer = Buffer.alloc(length);
    readSync(fd, buffer, 0, length, size - length);
    const lines = buffer.toString('utf8').split('\n');
    for (let index = lines.length - 1; index >= 0; index -= 1) {
      const line = lines[index];
      if (!line?.includes('"type":"text"')) continue;
      try {
        const event = JSON.parse(line) as { type?: unknown; text?: unknown };
        if (event.type === 'text' && typeof event.text === 'string' && event.text.trim()) return event.text;
      } catch {
        // a torn first line of the window
      }
    }
    return undefined;
  } catch {
    return undefined;
  } finally {
    closeSync(fd);
  }
}

export interface PhoneLatestProject {
  /** The project's display name. */
  workspace: string;
  dataDir?: string | undefined;
  run: (runId: string) => RunRecord | undefined;
}

/** Signals to items: only runs that still exist and are still in the state they were signalled for, capped. */
export function phoneLatestItems(signals: readonly PhoneTaskSignal[], project: (projectId: string) => PhoneLatestProject | undefined): PhoneLatestItem[] {
  const items: PhoneLatestItem[] = [];
  for (const signal of signals) {
    if (items.length >= PHONE_LATEST_MAX) break;
    const found = project(signal.projectId);
    const run = found?.run(signal.runId);
    if (!found || !run || run.status !== signal.status || phoneTaskKind(run) !== signal.kind) continue;
    const question = signal.kind === 'question' ? openAskQuestion(run) : undefined;
    const summary = phoneSummary(question ?? (found.dataDir ? lastAgentText(found.dataDir, run.id) : undefined));
    items.push({
      id: `${run.id}:${signal.status}:${signal.at}`,
      kind: signal.kind,
      projectId: signal.projectId,
      runId: run.id,
      workspace: found.workspace,
      title: phoneTitle(run),
      summary,
      at: signal.at,
    });
  }
  return items;
}

export const PHONE_INBOX_MAX = 20;

/**
 * When a run entered the state it waits on the user in. Stable while it stays there, so a polling phone
 * keys an item on it and notifies once per transition.
 */
export function phoneInboxAt(run: Pick<RunRecord, 'status' | 'createdAt' | 'startedAt' | 'finishedAt' | 'waitingSince' | 'awaitingAnswerSince'>): string {
  if (run.status === 'waiting') return run.waitingSince ?? run.awaitingAnswerSince ?? run.finishedAt ?? run.startedAt ?? run.createdAt;
  return run.finishedAt ?? run.startedAt ?? run.createdAt;
}

export interface PhoneInboxProject {
  id: string;
  /** The project's display name. */
  workspace: string;
  dataDir?: string | undefined;
  runs: () => readonly RunRecord[];
}

/**
 * Everything waiting on the user now (spec 2026-12-25-phone-reply-from-notification § 1b): every top-level
 * run in review, failed or waiting, newest first, capped. Summaries are read only for the items kept.
 */
export function phoneInboxItems(projects: readonly PhoneInboxProject[], max = PHONE_INBOX_MAX): PhoneLatestItem[] {
  const waiting: Array<{ project: PhoneInboxProject; run: RunRecord; kind: PhoneTaskKind; at: string }> = [];
  for (const project of projects) {
    let runs: readonly RunRecord[];
    try {
      runs = project.runs();
    } catch {
      continue;
    }
    for (const run of runs) {
      const kind = phoneTaskKind(run);
      if (kind) waiting.push({ project, run, kind, at: phoneInboxAt(run) });
    }
  }
  waiting.sort((a, b) => b.at.localeCompare(a.at));
  return waiting.slice(0, max).map(({ project, run, kind, at }) => {
    const question = kind === 'question' ? openAskQuestion(run) : undefined;
    return {
      id: `${run.id}:${run.status}:${at}`,
      kind,
      projectId: project.id,
      runId: run.id,
      workspace: project.workspace,
      title: phoneTitle(run),
      summary: phoneSummary(question ?? (project.dataDir ? lastAgentText(project.dataDir, run.id) : undefined)),
      at,
    };
  });
}
