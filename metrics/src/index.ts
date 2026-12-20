// One anonymous ping per install per day, for Ata (Sources/Ata/Metrics.swift)
// and the other apps that share this Worker. The request's IP address is never
// read, stored or logged; only the country Cloudflare derives from it.
// Two more endpoints, each 404 until its secret is set: /v1/click, which the
// website's server calls, and /v1/report, which reads the totals back.

import { report } from "./report";

export interface Env {
  DB: D1Database;
  /** Secret for POST /v1/click. */
  CLICK_TOKEN?: string;
  /** Secret for GET /v1/report. */
  REPORT_TOKEN?: string;
}

/** The apps allowed to report. Anything else is refused. */
export const APPS = ["ata", "polaris", "drexpenses", "mealmind", "almanac", "cabin", "deephealth"] as const;
export type App = (typeof APPS)[number];

export interface Ping {
  app: App;
  id: string;
  platform: "mac" | "ios";
  version: string;
  build: string;
  os: string;
  locale: string;
  /** Ata 3.4.0's own two counters; 0 for every other app. */
  meetings: number;
  minutes: number;
  /** Every other app's counters, by name. */
  counts: Record<string, number>;
  /** Ata's funnel counters. Empty when the ping didn't carry any. */
  funnel: Record<string, number>;
  /** Search Ads campaign id, or "organic". Null when the ping didn't carry one. */
  campaign: string | null;
}

const COMMON = ["id", "platform", "version", "build", "os", "locale"];
// What Ata 3.4.0 sends, with no `app`. Already in the field: never break it.
const LEGACY = [...COMMON, "meetings", "minutes"];
const SHARED = ["app", ...COMMON, "counts"];
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SHORT = /^[A-Za-z0-9._-]{1,32}$/;
const COUNTER = /^[a-z][a-z0-9_]{0,31}$/;
// `onboardingStep`, `paywallShown.limit`, `featureLocked.askMeetings`.
const FUNNEL_KEY = /^[a-z][A-Za-z0-9]{0,40}(\.[a-z][A-Za-z0-9]{0,40})?$/;
const CAMPAIGN = /^[A-Za-z0-9._-]{1,32}$/;
// Starts with a letter, so it is never mistaken for a Search Ads campaign id.
const CLICK_CAMPAIGN = /^[a-z][a-z0-9-]{0,31}$/;
const CLICK_COUNTRY = /^([A-Z]{2}|\?\?)$/;
// Every counter at its cap is already over 1 KB.
const MAX_BODY = 4096;
const MAX_COUNT = 10_000;
const MAX_COUNTERS = 8;
// Ata 4.1 knows 17 names, the next version 34. A refused ping is sent again
// forever, so this must be deployed ahead of an app that needs more.
const MAX_FUNNEL_KEYS = 48;

const hasExactly = (b: Record<string, unknown>, keys: string[]) =>
  Object.keys(b).length === keys.length && keys.every((k) => k in b);
const isCount = (v: unknown): v is number =>
  Number.isInteger(v) && (v as number) >= 0 && (v as number) <= MAX_COUNT;

function parseCounts(v: unknown): Record<string, number> | null {
  if (typeof v !== "object" || v === null || Array.isArray(v)) return null;
  const entries = Object.entries(v);
  if (entries.length > MAX_COUNTERS) return null;
  if (!entries.every(([k, n]) => COUNTER.test(k) && isCount(n))) return null;
  return Object.fromEntries(entries) as Record<string, number>;
}

function parseFunnel(v: unknown): Record<string, number> | null {
  if (typeof v !== "object" || v === null || Array.isArray(v)) return null;
  const entries = Object.entries(v);
  if (entries.length > MAX_FUNNEL_KEYS) return null;
  if (!entries.every(([k, n]) => FUNNEL_KEY.test(k) && isCount(n))) return null;
  return Object.fromEntries(entries) as Record<string, number>;
}

/** The body without the two optional keys, so the required shape stays exact. */
function required(b: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(b)) {
    if (k !== "funnel" && k !== "campaign") out[k] = v;
  }
  return out;
}

/** The ping, or null when it is anything other than exactly what an app sends. */
export function parse(body: unknown): Ping | null {
  if (typeof body !== "object" || body === null || Array.isArray(body)) return null;
  const b = body as Record<string, unknown>;
  const base = required(b);

  let app: App;
  let meetings = 0;
  let minutes = 0;
  let counts: Record<string, number> = {};
  if (hasExactly(base, LEGACY)) {
    if (!isCount(b.meetings) || !isCount(b.minutes)) return null;
    app = "ata";
    meetings = b.meetings;
    minutes = b.minutes;
  } else if (hasExactly(base, SHARED)) {
    if (!APPS.includes(b.app as App)) return null;
    const c = parseCounts(b.counts);
    if (!c) return null;
    app = b.app as App;
    counts = c;
  } else {
    return null;
  }

  let funnel: Record<string, number> = {};
  if ("funnel" in b) {
    const parsed = parseFunnel(b.funnel);
    if (!parsed) return null;
    funnel = parsed;
  }
  let campaign: string | null = null;
  if ("campaign" in b) {
    if (typeof b.campaign !== "string" || !CAMPAIGN.test(b.campaign)) return null;
    campaign = b.campaign;
  }

  const short = (v: unknown) => typeof v === "string" && SHORT.test(v);
  if (typeof b.id !== "string" || !UUID.test(b.id)) return null;
  if (b.platform !== "mac" && b.platform !== "ios") return null;
  if (![b.version, b.build, b.os, b.locale].every(short)) return null;
  return {
    app,
    id: b.id.toLowerCase(),
    platform: b.platform,
    version: b.version as string,
    build: b.build as string,
    os: b.os as string,
    locale: b.locale as string,
    meetings,
    minutes,
    counts,
    funnel,
    campaign,
  };
}

export interface Click {
  campaign: string;
  kind: "visit" | "download";
  country: string;
}

/** One landing visit or download, or null when it is anything else. */
export function parseClick(body: unknown): Click | null {
  if (typeof body !== "object" || body === null || Array.isArray(body)) return null;
  const b = body as Record<string, unknown>;
  if (!hasExactly(b, ["c", "kind", "country"])) return null;
  if (typeof b.c !== "string" || !CLICK_CAMPAIGN.test(b.c)) return null;
  if (b.kind !== "visit" && b.kind !== "download") return null;
  if (typeof b.country !== "string" || !CLICK_COUNTRY.test(b.country)) return null;
  return { campaign: b.c, kind: b.kind, country: b.country };
}

const empty = (status: number) => new Response(null, { status });
const today = () => new Date().toISOString().slice(0, 10);

/** The body as JSON, or the response that refuses it. */
async function readJSON(request: Request): Promise<unknown> {
  const text = await request.text();
  if (text.length > MAX_BODY) return empty(413);
  try {
    return JSON.parse(text);
  } catch {
    return empty(400);
  }
}

/** Compares digests, so neither the length nor the first wrong byte shows in the timing. */
async function authorized(request: Request, token: string): Promise<boolean> {
  const digest = (v: string) => crypto.subtle.digest("SHA-256", new TextEncoder().encode(v));
  const [given, wanted] = await Promise.all([
    digest(request.headers.get("Authorization") ?? ""),
    digest(`Bearer ${token}`),
  ]);
  return crypto.subtle.timingSafeEqual(given, wanted);
}

async function storePing(request: Request, env: Env): Promise<Response> {
  const json = await readJSON(request);
  if (json instanceof Response) return json;
  const ping = parse(json);
  if (!ping) return empty(400);

  const country = (request.cf?.country as string | undefined) ?? null;
  const day = today();
  // A second ping the same day adds to the first, counter by counter.
  await env.DB.prepare(
    `INSERT INTO pings (app, id, day, platform, version, build, os, locale, country, meetings, minutes, counts, funnel, campaign)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
     ON CONFLICT (app, id, day) DO UPDATE SET
       platform = excluded.platform, version = excluded.version, build = excluded.build,
       os = excluded.os, locale = excluded.locale, country = excluded.country,
       meetings = pings.meetings + excluded.meetings,
       minutes = pings.minutes + excluded.minutes,
       counts = (
         SELECT COALESCE(json_group_object(key, total), '{}') FROM (
           SELECT key, SUM(value) AS total FROM (
             SELECT key, value FROM json_each(pings.counts)
             UNION ALL
             SELECT key, value FROM json_each(excluded.counts)
           ) GROUP BY key
         )
       ),
       funnel = (
         SELECT COALESCE(json_group_object(key, total), '{}') FROM (
           SELECT key,
                  CASE WHEN key = 'onboardingStep' THEN MAX(value) ELSE SUM(value) END AS total
           FROM (
             SELECT key, value FROM json_each(pings.funnel)
             UNION ALL
             SELECT key, value FROM json_each(excluded.funnel)
           ) GROUP BY key
         )
       ),
       campaign = COALESCE(excluded.campaign, pings.campaign)`,
  )
    .bind(ping.app, ping.id, day, ping.platform, ping.version, ping.build, ping.os, ping.locale,
          country, ping.meetings, ping.minutes, JSON.stringify(ping.counts),
          JSON.stringify(ping.funnel), ping.campaign)
    .run();
  return empty(204);
}

async function storeClick(request: Request, env: Env): Promise<Response> {
  const json = await readJSON(request);
  if (json instanceof Response) return json;
  const click = parseClick(json);
  if (!click) return empty(400);
  await env.DB.prepare(
    `INSERT INTO clicks (day, campaign, kind, country, n) VALUES (?1, ?2, ?3, ?4, 1)
     ON CONFLICT (day, campaign, kind, country) DO UPDATE SET n = clicks.n + 1`,
  )
    .bind(today(), click.campaign, click.kind, click.country)
    .run();
  return empty(204);
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    switch (url.pathname) {
      case "/v1/ping":
        if (request.method !== "POST") return empty(405);
        return storePing(request, env);
      case "/v1/click":
        if (!env.CLICK_TOKEN) return empty(404);
        if (request.method !== "POST") return empty(405);
        if (!(await authorized(request, env.CLICK_TOKEN))) return empty(401);
        return storeClick(request, env);
      case "/v1/report":
        if (!env.REPORT_TOKEN) return empty(404);
        if (request.method !== "GET") return empty(405);
        if (!(await authorized(request, env.REPORT_TOKEN))) return empty(401);
        return report(env.DB, url.searchParams.get("format") === "html");
      default:
        return empty(404);
    }
  },
} satisfies ExportedHandler<Env>;
