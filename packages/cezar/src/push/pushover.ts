import type { PhoneLatestItem } from '@open-mercato/cezar-contract';

/**
 * Optional Pushover alerts for settled tasks (spec 2026-12-25-phone-reply-from-notification § 1c): an
 * instant buzz on the phone and watch for a build that cannot receive pushes. Off unless both
 * `CEZ_PUSHOVER_TOKEN` and `CEZ_PUSHOVER_USER` are set; `CEZ_PUSH=0` and `CEZ_DRY_RUN=1` keep it silent.
 * The text (workspace, task title, summary) goes to Pushover's servers: that is the opt-in.
 */

export const PUSHOVER_URL = 'https://api.pushover.net/1/messages.json';
const TIMEOUT_MS = 10_000;
/** A runaway workspace cannot spend the free 10k-a-month quota in an afternoon. */
export const PUSHOVER_MAX_PER_HOUR = 30;
const TITLE_MAX = 250;
const MESSAGE_MAX = 1024;

export interface PushoverConfig {
  token: string;
  user: string;
  /** The cockpit as the phone reaches it (an `https:` origin), for a tap that opens the task. */
  linkBase?: string;
  device?: string;
}

const KEY = /^[A-Za-z0-9]{30}$/;

/** `null` when off or misconfigured; a bad value is reported once by the caller through `problem`. */
export function pushoverConfig(env: NodeJS.ProcessEnv): { config: PushoverConfig | null; problem?: string } {
  const token = env.CEZ_PUSHOVER_TOKEN?.trim();
  const user = env.CEZ_PUSHOVER_USER?.trim();
  if (!token && !user) return { config: null };
  if (env.CEZ_PUSH === '0' || env.CEZ_DRY_RUN === '1') return { config: null };
  if (!token || !user || !KEY.test(token) || !KEY.test(user)) {
    return { config: null, problem: 'CEZ_PUSHOVER_TOKEN and CEZ_PUSHOVER_USER must both be 30-character Pushover keys; Pushover alerts are off' };
  }
  const config: PushoverConfig = { token, user };
  const link = env.CEZ_PUSHOVER_LINK?.trim();
  if (link) {
    try {
      const url = new URL(link);
      if (url.protocol === 'https:') config.linkBase = url.origin;
    } catch {
      // An unusable link only drops the tap target.
    }
  }
  const device = env.CEZ_PUSHOVER_DEVICE?.trim();
  if (device && /^[A-Za-z0-9_-]{1,25}$/.test(device)) config.device = device;
  return { config };
}

const KIND_LABEL: Record<PhoneLatestItem['kind'], string> = {
  review: 'Ready for review',
  failed: 'Failed',
  question: 'Waiting for you',
};

const cut = (text: string, max: number) => (text.length <= max ? text : `${text.slice(0, max - 1)}…`);

/** The form fields Pushover takes for one item. */
export function pushoverFields(config: PushoverConfig, item: PhoneLatestItem): Record<string, string> {
  const heading = [item.workspace, item.title].filter((part) => part.trim()).join(' · ') || 'Cezar';
  const message = item.summary ? `${KIND_LABEL[item.kind]}: ${item.summary}` : KIND_LABEL[item.kind];
  const fields: Record<string, string> = {
    token: config.token,
    user: config.user,
    title: cut(heading, TITLE_MAX),
    message: cut(message, MESSAGE_MAX),
    timestamp: String(Math.floor(Date.parse(item.at) / 1000) || Math.floor(Date.now() / 1000)),
  };
  if (config.device) fields.device = config.device;
  if (config.linkBase) {
    fields.url = `${config.linkBase}/p/${encodeURIComponent(item.projectId)}/tasks/${encodeURIComponent(item.runId)}`;
    fields.url_title = 'Open in cezar';
  }
  return fields;
}

export type PushoverPost = (url: string, body: URLSearchParams) => Promise<{ status: number }>;

const defaultPost: PushoverPost = async (url, body) => {
  const response = await fetch(url, { method: 'POST', body, signal: AbortSignal.timeout(TIMEOUT_MS) });
  await response.body?.cancel().catch(() => undefined);
  return { status: response.status };
};

export class PushoverSink {
  private readonly sent: number[] = [];
  private readonly seen = new Set<string>();
  private warned = false;
  private rejected = false;

  constructor(private readonly deps: {
    config: PushoverConfig;
    post?: PushoverPost;
    now?: () => number;
    warn?: (line: string) => void;
  }) {}

  /** One alert per item id, at most `PUSHOVER_MAX_PER_HOUR`; never throws. */
  async notify(item: PhoneLatestItem): Promise<boolean> {
    if (this.rejected || this.seen.has(item.id)) return false;
    const now = (this.deps.now ?? Date.now)();
    while (this.sent.length > 0 && now - this.sent[0]! > 3_600_000) this.sent.shift();
    if (this.sent.length >= PUSHOVER_MAX_PER_HOUR) return false;
    this.seen.add(item.id);
    if (this.seen.size > 500) this.seen.delete(this.seen.values().next().value!);
    this.sent.push(now);
    try {
      const { status } = await (this.deps.post ?? defaultPost)(PUSHOVER_URL, new URLSearchParams(pushoverFields(this.deps.config, item)));
      if (status >= 200 && status < 300) return true;
      // 4xx is a bad key or a disabled app: stop until restart rather than retrying a refusal forever.
      if (status >= 400 && status < 500 && status !== 429) {
        this.rejected = true;
        this.deps.warn?.(`cezar: Pushover refused the alert (HTTP ${status}); check CEZ_PUSHOVER_TOKEN and CEZ_PUSHOVER_USER. Alerts are off until restart.`);
      } else this.warnOnce(`cezar: Pushover alert failed (HTTP ${status})`);
    } catch (error) {
      this.warnOnce(`cezar: Pushover alert failed: ${error instanceof Error ? error.message : String(error)}`);
    }
    return false;
  }

  private warnOnce(line: string): void {
    if (this.warned) return;
    this.warned = true;
    this.deps.warn?.(line);
  }
}
