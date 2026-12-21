# ata-metrics

The server behind the anonymous daily count in Ata (`Sources/Ata/Metrics.swift`)
and the maintainer's other apps: Polaris, Dr. Expenses, MealMind, Almanac, Cabin
and DeepHealth. A Cloudflare Worker that accepts one JSON ping and stores it in D1,
one row per app per install per UTC day. It stays in this repo, under its first
name, because Ata 3.4.0 is already in the field pointing at it. It reads the country Cloudflare derives from the connection;
the IP address is never read, stored or logged, and request logs are off.

The app sends exactly:

```json
{"id": "<random UUID>", "platform": "mac", "version": "2.9.0", "build": "123",
 "os": "26.1", "locale": "pt-PT", "meetings": 2, "minutes": 45}
```

It sends nothing until the person has answered the question about it in setup, so
an install that never got that far is missing here, not counted as a zero.

Ata 4.0 may also send two optional fields. `funnel` is a handful of named
counters (0–10000), for example `{"onboardingStep": 4, "paywallShown.limit": 1}`.
`onboardingStep` is the furthest step reached (0–5; on the Mac 0–3 since setup
went from six steps to four, and on the iPhone renumbered after 4.2.0 as welcome,
use case, permissions, try it, connect, Pro — so split it by `version`), so a second ping the same day
keeps the higher one; every other counter adds. `campaign` is the Apple Search
Ads campaign id or `organic` from an iPhone, and from a Mac the slug of the
`ata://campaign?c=` link it was opened with. A key that is not one of those, or
a value past the cap, is refused with the rest of the ping. So is a funnel of more than 48
keys or a body over 4 KB. The app keeps sending a refused ping until it
is taken, so a Worker that accepts a new app's counters is deployed before that
app is released, and nothing a released app sends may ever be refused
(`test/compat.test.ts`).

That shape, with no `app`, is Ata's and always will be. Every other app sends:

```json
{"app": "polaris", "id": "<random UUID>", "platform": "ios", "version": "1.4.0",
 "build": "88", "os": "26.1", "locale": "en-GB", "counts": {"plans": 2}}
```

`app` must be one of `APPS` in `src/index.ts`. `counts` holds up to eight named
integers (0–10000), how many times something happened, never what. A second ping
the same day adds to the first, counter by counter.

Any other field, a missing required one, or free text is refused with 400.

## Clicks

`POST /v1/click` counts landing page visits and downloads per campaign. Only the
website's server calls it, never a visitor's browser, so no visitor's address
reaches this Worker.

```
Authorization: Bearer <CLICK_TOKEN>
{"c": "meta-kb-01", "kind": "download", "country": "PT"}
```

`c` is a campaign slug: lowercase letters, digits and hyphens, up to 32, starting
with a letter so it is never mistaken for a Search Ads campaign id. `kind` is
`visit` or `download`. `country` is two capitals, or `??` when unknown. All three
are required and nothing else is allowed. It answers 204, 400 for any other body,
401 for a wrong token, and 404 while `CLICK_TOKEN` is not set. The `clicks` table
holds one total per day, campaign, kind and country.

## Report

`GET /v1/report` returns the last four queries of `queries.sql` as JSON:
`{"funnel": [...], "clicks": [...], "dropoff": [...], "clients": [...]}`. With
`?format=html` it is a page with four tables and no scripts. It needs
`Authorization: Bearer <REPORT_TOKEN>`, answers 401 for a wrong one and 404 while
that secret is not set. The token is never accepted in the URL.

```bash
URL=https://ata-metrics.miguelpeixoto457.workers.dev/v1/report
curl -s -H "Authorization: Bearer $ATA_REPORT_TOKEN" "$URL" | jq '.funnel[0]'
curl -s -H "Authorization: Bearer $ATA_REPORT_TOKEN" "$URL?format=html" > /tmp/ata-report.html && open /tmp/ata-report.html
```

| Table | What it answers |
|---|---|
| `funnel` | By the week an install first reported, its first version, platform and campaign: installs, finished setup, first transcript, account, AI app connected, AI app asked something, second week |
| `clicks` | Visits and downloads per day and campaign, last 30 days |
| `dropoff` | The furthest setup step of installs that have not finished, last 30 days |
| `clients` | How many installs connected each AI app |

Reading them:

- "Installs" are devices that said yes to sharing. Downloads are in `clicks`.
- Only versions that send `onboardingDone` can show up as onboarded. Skip the rows
  of older ones in `funnel` and `dropoff`: their zeros mean "not measured".
- Setup steps are numbered per version, so never add `dropoff` rows across
  versions. Step 0 is the first; -1 means no step was reported.
- `d7_alive` and `d7_recording` are out of `d7_eligible`, the installs whose days
  7 to 13 are over. The Mac app opens at login, so `d7_alive` mostly means "still
  installed"; `d7_recording` means it recorded a meeting in those days.

## Numbers

```bash
./report.sh
```

Per app: installs active today / this week / this month, by version, by country,
by OS; Ata's meetings and minutes per week; every other app's counters per week;
Ata's daily funnel (installs, onboarded, paywall by trigger, trial, paid) by
version and campaign; and the four tables of the report above. `queries.sql` and
`src/report.ts` hold the same SQL for those four, and a test fails if they differ.

Name each Apple Search Ads campaign for its one ad set. The attribution API
returns `campaignId`, not the campaign's name, so the daily view stays readable
only when that id means one ad set.

A new app: add its id to `APPS`, deploy, and point its `MetricsURL` here.

## Develop

```bash
npm ci
npm test                                   # tsc + vitest in workerd
```

## Deploy

In this order, from `metrics/`. The migrations only add a table and a view, so the
Worker already running is not affected by them. The new code needs both.

```bash
npm ci && npm test
npx wrangler d1 migrations apply ata-metrics --remote   # 0004_clicks, 0005_install_facts
npx wrangler deploy
```

Then the two secrets, once. Each prompts for a value; make one with
`openssl rand -hex 32` and keep it in a password manager, never in this repo.
Until a secret is set its endpoint answers 404. The website's server needs the
same `CLICK_TOKEN`.

```bash
npx wrangler secret put CLICK_TOKEN
npx wrangler secret put REPORT_TOKEN
```

Check it:

```bash
BASE=https://ata-metrics.miguelpeixoto457.workers.dev
curl -s -o /dev/null -w '%{http_code}\n' "$BASE/v1/ping"     # 405
curl -s -o /dev/null -w '%{http_code}\n' "$BASE/v1/report"   # 401, or 404 with no secret
curl -s -o /dev/null -w '%{http_code}\n' -X POST "$BASE/v1/click"   # 401, or 404 with no secret
curl -s -H "Authorization: Bearer $ATA_REPORT_TOKEN" "$BASE/v1/report" | jq 'keys'
./report.sh
```

Deployed at `https://ata-metrics.miguelpeixoto457.workers.dev/v1/ping`, the
`AtaMetricsURL` in both Info.plists. A fork without that key sends nothing.
