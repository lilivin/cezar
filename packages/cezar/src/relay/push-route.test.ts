import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { phoneInboxResponseSchema, phoneLatestResponseSchema, phoneSignalEventSchema } from '@open-mercato/cezar-contract';
import { basename } from 'node:path';
import { RunStore } from '../runs/store.ts';
import { createApp } from '../server/server.ts';
import type { RunManager } from '../workflows/run.ts';
import { identityFromRoot, type RelayIdentityStore } from './identity.ts';
import { runInRelayScope } from './scope.ts';
import { MAX_GRANT_IDS } from './devices.ts';
import { RelayService } from './service.ts';
import { b64u } from './wire.ts';

vi.mock('../core/backend-detect.ts', () => ({ detectEnvironment: async () => [] }));

const ORIGIN = 'https://relay.example.test';
const SAVED = ['CEZ_HOME', 'CEZ_RELAY_URL', 'CEZ_RELAY', 'CEZ_PUSH', 'CEZ_REMOTE'] as const;
const DEVICE = 'dXtIS8djB99atVWpeg3BQw';
const OTHER = 'AAAAAAAAAAAAAAAAAAAAAA';
const KEY43 = 'A'.repeat(43);
const GRANT = { grant: 'sealed-grant', grantId: 'BBBBBBBBBBBBBBBBBBBBBB', expiresAt: 1_801_267_200 };
const JSON_HEADERS = { 'content-type': 'application/json' };
const identity = identityFromRoot(Buffer.alloc(32, 7));

describe('/workspace/phone/push (spec R5)', () => {
  const saved = new Map<string, string | undefined>();
  let home: string;
  let repoRoot: string;
  let relayDir: string;
  let store: RunStore;
  let relay: RelayService;

  beforeEach(() => {
    for (const key of SAVED) saved.set(key, process.env[key]);
    for (const key of SAVED) delete process.env[key];
    home = mkdtempSync(join(realpathSync(tmpdir()), 'cez-push-home-'));
    repoRoot = mkdtempSync(join(realpathSync(tmpdir()), 'cez-push-repo-'));
    relayDir = join(home, 'relay');
    mkdirSync(relayDir, { recursive: true });
    process.env.CEZ_HOME = home;
    process.env.CEZ_RELAY_URL = ORIGIN;
    writeFileSync(join(relayDir, 'devices.json'), JSON.stringify({
      devices: [DEVICE, OTHER].map((deviceId) => ({ deviceId, label: 'Phone', platform: 'android', relayKey: KEY43, noiseKey: KEY43, addedAt: '', grants: [] })),
    }));
    mkdirSync(join(repoRoot, '.ai/cezar'), { recursive: true });
    store = RunStore.open(join(repoRoot, '.ai/cezar'));
    relay = new RelayService({ directory: relayDir, env: process.env, identity: { load: async () => identity, ensure: async () => identity } as unknown as RelayIdentityStore });
  });

  afterEach(() => {
    relay.dispose();
    store.flush();
    for (const dir of [home, repoRoot]) rmSync(dir, { recursive: true, force: true });
    for (const key of SAVED) {
      const value = saved.get(key);
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });

  const makeApp = () => createApp({ repoRoot, store, manager: {} as RunManager, version: '0.0.0-test', relay });
  const asPhone = (app: ReturnType<typeof makeApp>, init?: RequestInit, deviceId = DEVICE): Promise<Response> =>
    Promise.resolve(runInRelayScope({ deviceId }, () => app.request('/api/v1/workspace/phone/push', init)));
  const putGrant = (body: unknown = GRANT): RequestInit => ({ method: 'PUT', headers: JSON_HEADERS, body: JSON.stringify(body) });
  const rows = () => (JSON.parse(readFileSync(join(relayDir, 'devices.json'), 'utf8')) as { devices: Array<{ deviceId: string; grants: string[]; push?: unknown }> }).devices;

  it('refuses every method outside a relay scope, so the desktop cannot hand a grant for a phone', async () => {
    const app = makeApp();
    for (const init of [undefined, putGrant(), { method: 'DELETE' }]) {
      const response = await app.request('/api/v1/workspace/phone/push', { ...init, headers: { ...JSON_HEADERS, host: '127.0.0.1' } });
      expect(response.status).toBe(403);
    }
    expect(rows().every((row) => row.push === undefined)).toBe(true);
  });

  it('gives the phone the Ed25519 key a grant must name', async () => {
    const response = await asPhone(makeApp());
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ available: true, cezarKey: b64u(identity.edPublic) });
  });

  it('stores the grant on the calling device only, and Remove would deny it', async () => {
    const app = makeApp();
    const response = await asPhone(app, putGrant());
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ grantId: GRANT.grantId, grantExpiresAt: GRANT.expiresAt });
    const [mine, other] = rows();
    expect(mine).toMatchObject({ push: GRANT, grants: [GRANT.grantId] });
    expect(other?.push).toBeUndefined();
    const list = await (await app.request('/api/v1/workspace/phones', { headers: { host: '127.0.0.1' } })).json() as { phones: Array<{ deviceId: string; push?: boolean }> };
    expect(list.phones.find((phone) => phone.deviceId === DEVICE)?.push).toBe(true);
    expect(list.phones.find((phone) => phone.deviceId === OTHER)).not.toHaveProperty('push');
    expect(relay.remove(DEVICE)).toBe(true);
    const removal = (JSON.parse(readFileSync(join(relayDir, 'devices.json'), 'utf8')) as { pendingRemovals: Array<{ grants: string[] }> }).pendingRemovals;
    expect(removal[0]?.grants).toEqual([GRANT.grantId]);
  });

  it('keeps an old grant id after a renewal, so Remove still denies it', async () => {
    const app = makeApp();
    await asPhone(app, putGrant());
    await asPhone(app, putGrant({ ...GRANT, grant: 'renewed', grantId: 'CCCCCCCCCCCCCCCCCCCCCC' }));
    expect(rows()[0]).toMatchObject({ grants: [GRANT.grantId, 'CCCCCCCCCCCCCCCCCCCCCC'], push: { grant: 'renewed' } });
  });

  it('refuses a new grant once the id list is full, rather than evict an id Remove must deny', async () => {
    const full = Array.from({ length: MAX_GRANT_IDS }, (_, i) => `id${String(i).padStart(20, '0')}`);
    const file = JSON.parse(readFileSync(join(relayDir, 'devices.json'), 'utf8')) as { devices: Array<{ grants: string[] }> };
    file.devices[0]!.grants = full;
    writeFileSync(join(relayDir, 'devices.json'), JSON.stringify(file));
    const response = await asPhone(makeApp(), putGrant());
    expect(response.status).toBe(409);
    expect(rows()[0]).toMatchObject({ grants: full });
    expect(rows()[0]?.push).toBeUndefined();
  });

  it('refuses a body with any other key', async () => {
    const response = await asPhone(makeApp(), putGrant({ ...GRANT, token: 'fcm-token' }));
    expect(response.status).toBe(400);
    expect(rows()[0]?.push).toBeUndefined();
  });

  it('DELETE clears only the grant, and the id stays listed for Remove', async () => {
    const app = makeApp();
    await asPhone(app, putGrant());
    const response = await asPhone(app, { method: 'DELETE' });
    expect(await response.json()).toEqual({ ok: true });
    expect(rows()[0]).toMatchObject({ grants: [GRANT.grantId] });
    expect(rows()[0]?.push).toBeUndefined();
  });

  it('CEZ_PUSH=0 reports push unavailable and takes no grant', async () => {
    process.env.CEZ_PUSH = '0';
    const app = makeApp();
    expect(await (await asPhone(app)).json()).toEqual({ available: false });
    expect((await asPhone(app, putGrant())).status).toBe(409);
    expect(rows()[0]?.push).toBeUndefined();
  });

  it('answers 404 for a scope whose device has no row', async () => {
    const response = await asPhone(makeApp(), undefined, 'ZZZZZZZZZZZZZZZZZZZZZZ');
    expect(response.status).toBe(404);
  });

  it('names the manager of the latest push for the tap, and drops it once the manager is gone', async () => {
    const app = makeApp();
    await asPhone(app, putGrant());
    relay.signalPush('no-such-manager', 'message');
    const state = await (await asPhone(app)).json() as Record<string, unknown>;
    expect(state).not.toHaveProperty('managerId');
  });
});

describe('/workspace/phone/signals (spec R5, stage 1)', () => {
  const saved = new Map<string, string | undefined>();
  let home: string;
  let repoRoot: string;
  let store: RunStore;
  let relay: RelayService;

  beforeEach(() => {
    for (const key of SAVED) saved.set(key, process.env[key]);
    for (const key of SAVED) delete process.env[key];
    home = mkdtempSync(join(realpathSync(tmpdir()), 'cez-signal-home-'));
    repoRoot = mkdtempSync(join(realpathSync(tmpdir()), 'cez-signal-repo-'));
    const relayDir = join(home, 'relay');
    mkdirSync(relayDir, { recursive: true });
    process.env.CEZ_HOME = home;
    process.env.CEZ_RELAY_URL = ORIGIN;
    writeFileSync(join(relayDir, 'devices.json'), JSON.stringify({
      devices: [{ deviceId: DEVICE, label: 'Phone', platform: 'android', relayKey: KEY43, noiseKey: KEY43, addedAt: '', grants: [] }],
    }));
    mkdirSync(join(repoRoot, '.ai/cezar'), { recursive: true });
    store = RunStore.open(join(repoRoot, '.ai/cezar'));
    relay = new RelayService({ directory: relayDir, env: process.env, identity: { load: async () => identity, ensure: async () => identity } as unknown as RelayIdentityStore });
  });

  afterEach(() => {
    relay.dispose();
    store.flush();
    for (const dir of [home, repoRoot]) rmSync(dir, { recursive: true, force: true });
    for (const key of SAVED) {
      const value = saved.get(key);
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });

  const makeApp = () => createApp({ repoRoot, store, manager: {} as RunManager, version: '0.0.0-test', relay });
  const open = (app: ReturnType<typeof makeApp>, deviceId = DEVICE, signal?: AbortSignal): Promise<Response> =>
    Promise.resolve(runInRelayScope({ deviceId }, () => app.request('/api/v1/workspace/phone/signals', signal ? { signal } : undefined)));

  it('refuses outside a relay scope, and for a device with no row', async () => {
    const app = makeApp();
    expect((await app.request('/api/v1/workspace/phone/signals', { headers: { host: '127.0.0.1' } })).status).toBe(403);
    expect((await open(app, 'ZZZZZZZZZZZZZZZZZZZZZZ')).status).toBe(404);
  });

  it('says ready, carries a delivered signal, and unregisters on abort', async () => {
    const app = makeApp();
    const aborter = new AbortController();
    const response = await open(app, DEVICE, aborter.signal);
    expect(response.status).toBe(200);
    expect(response.headers.get('content-type')).toContain('text/event-stream');
    const reader = response.body!.getReader();
    const decoder = new TextDecoder();
    let text = '';
    const readUntil = async (needle: string) => {
      while (!text.includes(needle)) text += decoder.decode((await reader.read()).value);
    };
    await readUntil('event: ready');
    const opened = relay as unknown as { signalStreams: Map<string, Set<(managerId: string | undefined, subject?: { projectId: string; runId: string }) => void>> };
    const streams = opened.signalStreams.get(DEVICE);
    expect(streams?.size).toBe(1);
    for (const send of streams!) send('manager-1');
    await readUntil('event: signal');
    await readUntil('}');
    expect(text).toContain('data: {"managerId":"manager-1"}');
    // A task's signal names its subject and no manager (spec 2026-12-25-phone-reply-from-notification).
    for (const send of streams!) send(undefined, { projectId: 'p1', runId: 'r1' });
    await readUntil('"runId":"r1"}}');
    const data = [...text.matchAll(/data: (\{.*\})/g)].at(-1)?.[1];
    expect(phoneSignalEventSchema.strict().parse(JSON.parse(data!))).toEqual({ subject: { projectId: 'p1', runId: 'r1' } });
    aborter.abort();
    await reader.cancel().catch(() => undefined);
    await vi.waitFor(() => expect(opened.signalStreams.has(DEVICE)).toBe(false));
  });

  it('opens nothing under CEZ_PUSH=0', async () => {
    process.env.CEZ_PUSH = '0';
    expect((await open(makeApp())).status).toBe(409);
  });

  describe('push prefs (spec 2026-11-20-phone-notifications-inbox)', () => {
    const PREFS = { push: ['question', 'approval'], icon: ['question'], quiet: { from: '22:00', to: '07:00', timeZone: 'Europe/Warsaw' }, understands: ['attention', 'count'] };
    const put = (body: unknown): RequestInit => ({ method: 'PUT', headers: JSON_HEADERS, body: JSON.stringify(body) });
    const phoneCall = (app: ReturnType<typeof makeApp>, init?: RequestInit, deviceId = DEVICE) =>
      Promise.resolve(runInRelayScope({ deviceId }, () => app.request('/api/v1/workspace/phone/push/prefs', init)));
    const local = (path: string, init?: RequestInit) => app().request(path, { ...init, headers: { ...JSON_HEADERS, host: '127.0.0.1' } });
    let built: ReturnType<typeof makeApp> | undefined;
    const app = () => (built ??= makeApp());
    afterEach(() => { built = undefined; });

    it('answers the defaults until the phone saves, never a 404 for a paired phone, then keeps what it chose', async () => {
      expect(await (await phoneCall(app())).json()).toEqual({
        push: ['question', 'approval', 'task', 'review', 'failed', 'message'],
        icon: ['question', 'approval', 'task', 'review', 'message'],
        understands: ['attention'],
      });
      expect((await phoneCall(app(), put(PREFS))).status).toBe(200);
      expect(await (await phoneCall(app())).json()).toEqual(PREFS);
      expect((await phoneCall(app(), undefined, OTHER)).status).toBe(404);
    });

    it('refuses an unknown kind or time zone, keeping the saved prefs, and is unreachable from the desktop', async () => {
      await phoneCall(app(), put(PREFS));
      expect((await phoneCall(app(), put({ ...PREFS, push: ['everything'] }))).status).toBe(400);
      expect((await phoneCall(app(), put({ ...PREFS, quiet: { ...PREFS.quiet, timeZone: 'Mars/Olympus' } }))).status).toBe(400);
      expect(await (await phoneCall(app())).json()).toEqual(PREFS);
      expect((await local('/api/v1/workspace/phone/push/prefs')).status).toBe(403);
    });

    it('lets the computer edit a phone’s settings but not what its app understands, and lists them', async () => {
      await phoneCall(app(), put(PREFS));
      const { understands: _understands, ...settings } = PREFS;
      const edited = await local(`/api/v1/workspace/phones/${DEVICE}/prefs`, put({ ...settings, push: ['message'] }));
      expect(edited.status).toBe(200);
      expect(await edited.json()).toEqual({ ...PREFS, push: ['message'] });
      expect((await local(`/api/v1/workspace/phones/${DEVICE}/prefs`, put(PREFS))).status).toBe(400);
      const list = await (await local('/api/v1/workspace/phones')).json() as { phones: Array<{ deviceId: string; prefs: unknown }> };
      expect(list.phones.find((phone) => phone.deviceId === DEVICE)?.prefs).toEqual({ ...PREFS, push: ['message'] });
    });
  });
});

describe('/workspace/phone/latest (spec 2026-12-25-phone-reply-from-notification § 2)', () => {
  const saved = new Map<string, string | undefined>();
  let home: string;
  let repoRoot: string;
  let relayDir: string;
  let store: RunStore;
  let relay: RelayService;

  beforeEach(() => {
    for (const key of SAVED) saved.set(key, process.env[key]);
    for (const key of SAVED) delete process.env[key];
    home = mkdtempSync(join(realpathSync(tmpdir()), 'cez-latest-home-'));
    repoRoot = mkdtempSync(join(realpathSync(tmpdir()), 'cez-latest-repo-'));
    relayDir = join(home, 'relay');
    mkdirSync(relayDir, { recursive: true });
    process.env.CEZ_HOME = home;
    process.env.CEZ_RELAY_URL = ORIGIN;
    writeFileSync(join(relayDir, 'devices.json'), JSON.stringify({
      devices: [
        { deviceId: DEVICE, label: 'Phone', platform: 'ios', relayKey: KEY43, noiseKey: KEY43, addedAt: '', grants: [] },
        // This phone pushes no reviews: it is never told about one.
        { deviceId: OTHER, label: 'Phone', platform: 'ios', relayKey: KEY43, noiseKey: KEY43, addedAt: '', grants: [], prefs: { push: ['question'], icon: ['question'], understands: ['attention'] } },
      ],
    }));
    mkdirSync(join(repoRoot, '.ai/cezar'), { recursive: true });
    store = RunStore.open(join(repoRoot, '.ai/cezar'));
    relay = new RelayService({ directory: relayDir, env: process.env, identity: { load: async () => identity, ensure: async () => identity } as unknown as RelayIdentityStore });
  });

  afterEach(() => {
    relay.dispose();
    store.flush();
    for (const dir of [home, repoRoot]) rmSync(dir, { recursive: true, force: true });
    for (const key of SAVED) {
      const value = saved.get(key);
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });

  const makeApp = () => createApp({ repoRoot, store, manager: {} as RunManager, version: '0.0.0-test', relay });
  const latest = (app: ReturnType<typeof makeApp>, deviceId = DEVICE): Promise<Response> =>
    Promise.resolve(runInRelayScope({ deviceId }, () => app.request('/api/v1/workspace/phone/latest')));

  it('refuses outside a relay scope, for a device with no row, and under CEZ_PUSH=0', async () => {
    const app = makeApp();
    expect((await app.request('/api/v1/workspace/phone/latest', { headers: { host: '127.0.0.1' } })).status).toBe(403);
    expect((await latest(app, 'ZZZZZZZZZZZZZZZZZZZZZZ')).status).toBe(404);
    process.env.CEZ_PUSH = '0';
    expect((await latest(app)).status).toBe(409);
  });

  it('lists a top-level run that settled for review, with its workspace, title and summary, until it moves on', async () => {
    const app = makeApp();
    expect(await (await latest(app)).json()).toEqual({ items: [] });
    const run = store.createRun({ title: 'Ten intro loops', workflow: 'quick-task', task: 'Render ten intro loops', steps: [] });
    store.updateRun(run.id, { status: 'running' });
    store.appendEvent(run.id, { type: 'text', text: '## Done\nRendered **10 loops**, waiting for review.\nCEZ:DONE' });
    store.updateRun(run.id, { status: 'review' });
    let body: { items: Array<Record<string, unknown>> } = { items: [] };
    await vi.waitFor(async () => {
      body = phoneLatestResponseSchema.parse(await (await latest(app)).json());
      expect(body.items).toHaveLength(1);
    });
    expect(body.items[0]).toMatchObject({
      kind: 'review', runId: run.id, workspace: basename(repoRoot), title: 'Ten intro loops',
      summary: 'Done Rendered 10 loops, waiting for review.',
    });
    expect(body.items[0]!.id).toBe(`${run.id}:review:${body.items[0]!.at}`);
    expect(await (await latest(app, OTHER)).json()).toEqual({ items: [] });
    // Answered from the desktop: the item drops out.
    store.updateRun(run.id, { status: 'running' });
    expect(await (await latest(app)).json()).toEqual({ items: [] });
  });

  const inbox = (app: ReturnType<typeof makeApp>, deviceId = DEVICE): Promise<Response> =>
    Promise.resolve(runInRelayScope({ deviceId }, () => app.request('/api/v1/workspace/phone/inbox')));

  it('inbox (§ 1b) refuses like latest: outside a relay scope, for a device with no row, and under CEZ_PUSH=0', async () => {
    const app = makeApp();
    expect((await app.request('/api/v1/workspace/phone/inbox', { headers: { host: '127.0.0.1' } })).status).toBe(403);
    expect((await inbox(app, 'ZZZZZZZZZZZZZZZZZZZZZZ')).status).toBe(404);
    process.env.CEZ_PUSH = '0';
    expect((await inbox(app)).status).toBe(409);
  });

  it('inbox (§ 1b) lists what waits on the user now, signalled or not, newest first, until it moves on', async () => {
    const reviewed = store.createRun({ title: 'Ten intro loops', workflow: 'quick-task', task: 'Render ten intro loops', steps: [] });
    store.appendEvent(reviewed.id, { type: 'text', text: 'Rendered **10 loops**.' });
    store.updateRun(reviewed.id, { status: 'review', finishedAt: '2026-12-25T09:00:00.000Z' });
    const failed = store.createRun({ title: 'Deploy', workflow: 'quick-task', task: 'Deploy', steps: [] });
    store.updateRun(failed.id, { status: 'failed', finishedAt: '2026-12-25T09:30:00.000Z' });
    const busy = store.createRun({ title: 'Busy', workflow: 'quick-task', task: 'Busy', steps: [] });
    store.updateRun(busy.id, { status: 'running' });
    // Built after the transitions: no signal was ever raised, and the inbox still lists them.
    const app = makeApp();
    const body = phoneInboxResponseSchema.parse(await (await inbox(app)).json());
    expect(body.items.map((item) => `${item.runId}:${item.kind}`)).toEqual([`${failed.id}:failed`, `${reviewed.id}:review`]);
    expect(body.items[1]).toMatchObject({
      id: `${reviewed.id}:review:2026-12-25T09:00:00.000Z`, workspace: basename(repoRoot), title: 'Ten intro loops',
      summary: 'Rendered 10 loops.', at: '2026-12-25T09:00:00.000Z',
    });
    store.updateRun(failed.id, { status: 'running' });
    const after = phoneInboxResponseSchema.parse(await (await inbox(app)).json());
    expect(after.items.map((item) => item.runId)).toEqual([reviewed.id]);
  });

  it('raises nothing for a dispatched child', async () => {
    const app = makeApp();
    const run = store.createRun({ title: 'child', workflow: 'quick-task', task: 'child', steps: [] });
    store.updateRun(run.id, { dispatch: { parentRunId: 'parent', rootRunId: 'parent' } as unknown as Parameters<RunStore['updateRun']>[1]['dispatch'] });
    store.updateRun(run.id, { status: 'review' });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(await (await latest(app)).json()).toEqual({ items: [] });
  });
});
