import { describe, expect, it, vi } from 'vitest';
import type { PhoneLatestItem } from '@open-mercato/cezar-contract';
import { PUSHOVER_MAX_PER_HOUR, PUSHOVER_URL, PushoverSink, pushoverConfig, pushoverFields } from './pushover.ts';

const TOKEN = 'a'.repeat(30);
const USER = 'u'.repeat(30);
const item = (id = 'r1:review:2026-12-28T10:00:00.000Z'): PhoneLatestItem => ({
  id,
  kind: 'review',
  projectId: 'animations',
  runId: 'r1',
  workspace: 'Animations',
  title: 'Ten intro loops',
  summary: 'Rendered 10 loops.',
  at: '2026-12-28T10:00:00.000Z',
});

describe('pushoverConfig', () => {
  it('is off with no keys, and silent under CEZ_PUSH=0 or dry run', () => {
    expect(pushoverConfig({})).toEqual({ config: null });
    expect(pushoverConfig({ CEZ_PUSHOVER_TOKEN: TOKEN, CEZ_PUSHOVER_USER: USER, CEZ_PUSH: '0' })).toEqual({ config: null });
    expect(pushoverConfig({ CEZ_PUSHOVER_TOKEN: TOKEN, CEZ_PUSHOVER_USER: USER, CEZ_DRY_RUN: '1' })).toEqual({ config: null });
  });

  it('reports a half or malformed setup instead of sending', () => {
    expect(pushoverConfig({ CEZ_PUSHOVER_TOKEN: TOKEN }).config).toBeNull();
    expect(pushoverConfig({ CEZ_PUSHOVER_TOKEN: TOKEN }).problem).toMatch(/must both be/);
    expect(pushoverConfig({ CEZ_PUSHOVER_TOKEN: 'short', CEZ_PUSHOVER_USER: USER }).problem).toMatch(/30-character/);
  });

  it('keeps only an https link origin and a plain device name', () => {
    const { config } = pushoverConfig({
      CEZ_PUSHOVER_TOKEN: TOKEN, CEZ_PUSHOVER_USER: USER, CEZ_PUSHOVER_LINK: 'https://mac.tail1234.ts.net/some/path', CEZ_PUSHOVER_DEVICE: 'iphone',
    });
    expect(config).toEqual({ token: TOKEN, user: USER, linkBase: 'https://mac.tail1234.ts.net', device: 'iphone' });
    expect(pushoverConfig({ CEZ_PUSHOVER_TOKEN: TOKEN, CEZ_PUSHOVER_USER: USER, CEZ_PUSHOVER_LINK: 'http://insecure' }).config?.linkBase).toBeUndefined();
  });
});

describe('pushoverFields', () => {
  it('names the workspace and task, labels the kind, and links the task', () => {
    const fields = pushoverFields({ token: TOKEN, user: USER, linkBase: 'https://cockpit.example' }, item());
    expect(fields).toMatchObject({
      title: 'Animations · Ten intro loops',
      message: 'Ready for review: Rendered 10 loops.',
      url: 'https://cockpit.example/p/animations/tasks/r1',
      url_title: 'Open in cezar',
      timestamp: String(Date.parse('2026-12-28T10:00:00.000Z') / 1000),
    });
  });

  it('falls back to the kind alone with no summary, and leaves out the link without a base', () => {
    const fields = pushoverFields({ token: TOKEN, user: USER }, { ...item(), kind: 'question', summary: '' });
    expect(fields.message).toBe('Waiting for you');
    expect(fields).not.toHaveProperty('url');
  });
});

describe('PushoverSink', () => {
  it('posts once per item id', async () => {
    const post = vi.fn(async (_url: string, _body: URLSearchParams) => ({ status: 200 }));
    const sink = new PushoverSink({ config: { token: TOKEN, user: USER }, post });
    expect(await sink.notify(item())).toBe(true);
    expect(await sink.notify(item())).toBe(false);
    expect(post).toHaveBeenCalledTimes(1);
    expect(post.mock.calls[0]![0]).toBe(PUSHOVER_URL);
  });

  it('caps alerts per hour', async () => {
    let now = 0;
    const post = vi.fn(async () => ({ status: 200 }));
    const sink = new PushoverSink({ config: { token: TOKEN, user: USER }, post, now: () => now });
    for (let i = 0; i < PUSHOVER_MAX_PER_HOUR + 5; i += 1) await sink.notify(item(`id-${i}`));
    expect(post).toHaveBeenCalledTimes(PUSHOVER_MAX_PER_HOUR);
    now = 3_600_001;
    expect(await sink.notify(item('later'))).toBe(true);
  });

  it('stops after a refusal and warns once on a transient failure, never throwing', async () => {
    const warn = vi.fn();
    const refused = new PushoverSink({ config: { token: TOKEN, user: USER }, post: async () => ({ status: 400 }), warn });
    await refused.notify(item('a'));
    expect(await refused.notify(item('b'))).toBe(false);
    expect(warn).toHaveBeenCalledTimes(1);

    const flaky = vi.fn(async () => { throw new Error('offline'); });
    const warnFlaky = vi.fn();
    const sink = new PushoverSink({ config: { token: TOKEN, user: USER }, post: flaky, warn: warnFlaky });
    await sink.notify(item('c'));
    await sink.notify(item('d'));
    expect(flaky).toHaveBeenCalledTimes(2);
    expect(warnFlaky).toHaveBeenCalledTimes(1);
  });
});
