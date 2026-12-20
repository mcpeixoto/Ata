-- Run them all with ./report.sh. One at a time:
-- npx wrangler d1 execute ata-metrics --remote --command "SELECT ..."

-- Active installs per app: today, last 7 days, last 30 days, ever.
SELECT app,
  COUNT(DISTINCT CASE WHEN day = date('now') THEN id END)             AS dau,
  COUNT(DISTINCT CASE WHEN day > date('now', '-7 days') THEN id END)  AS wau,
  COUNT(DISTINCT CASE WHEN day > date('now', '-30 days') THEN id END) AS mau,
  COUNT(DISTINCT id)                                                  AS installs_ever
FROM pings GROUP BY app ORDER BY mau DESC, app;

-- Active installs in the last 30 days by app, platform and version.
SELECT app, platform, version, COUNT(DISTINCT id) AS installs
FROM pings WHERE day > date('now', '-30 days')
GROUP BY app, platform, version ORDER BY app, installs DESC;

-- By app and country, last 30 days.
SELECT app, COALESCE(country, '??') AS country, COUNT(DISTINCT id) AS installs
FROM pings WHERE day > date('now', '-30 days')
GROUP BY app, country ORDER BY app, installs DESC;

-- Ata: meetings and minutes recorded per week.
SELECT strftime('%Y-W%W', day) AS week, platform,
       SUM(meetings) AS meetings, SUM(minutes) AS minutes, COUNT(DISTINCT id) AS installs
FROM pings WHERE app = 'ata' GROUP BY week, platform ORDER BY week DESC LIMIT 26;

-- Every other app: each counter's weekly total.
SELECT p.app, strftime('%Y-W%W', p.day) AS week, c.key AS counter, SUM(c.value) AS total,
       COUNT(DISTINCT p.id) AS installs
FROM pings p, json_each(p.counts) c
GROUP BY p.app, week, c.key ORDER BY week DESC, p.app, c.key LIMIT 200;

-- OS versions by app, last 30 days.
SELECT app, platform, os, COUNT(DISTINCT id) AS installs
FROM pings WHERE day > date('now', '-30 days')
GROUP BY app, platform, os ORDER BY app, installs DESC;

-- Ata daily funnel: installs, then onboarded, paywall by trigger, trial, paid.
-- By platform, version and campaign. installs and onboarded are devices;
-- the other stages are event totals. (none) means the ping carried no campaign.
-- Name each Search Ads campaign for its one ad set: the API returns the id, not the name.
SELECT day, platform, version, campaign, stage, detail, n
FROM funnel_daily
ORDER BY day DESC, platform, version, campaign,
  CASE stage
    WHEN 'installs' THEN 0
    WHEN 'onboarded' THEN 1
    WHEN 'paywall' THEN 2
    WHEN 'trial' THEN 3
    WHEN 'paid' THEN 4
    ELSE 5
  END,
  detail
LIMIT 400;

-- Ata by first-seen week, version, platform and campaign: installs, then how many
-- finished setup, got a transcript, made an account, connected an AI app, had it ask.
-- d7_alive and d7_recording are out of d7_eligible, the installs whose second week is over.
-- Versions that predate onboardingDone show 0 onboarded.
SELECT strftime('%Y-W%W', first_day) AS week, first_version AS version, platform, campaign,
  COUNT(*) AS installs, SUM(onboarded) AS onboarded, SUM(first_transcript) AS first_transcript,
  SUM(account) AS account, SUM(ai_connected) AS ai_connected, SUM(agent_called) AS agent_called,
  SUM(first_day <= date('now', '-14 days')) AS d7_eligible,
  SUM(d7_alive AND first_day <= date('now', '-14 days')) AS d7_alive,
  SUM(d7_recording AND first_day <= date('now', '-14 days')) AS d7_recording
FROM install_facts WHERE first_day >= date('now', '-56 days')
GROUP BY week, first_version, platform, campaign ORDER BY week DESC, installs DESC;

-- Landing visits and downloads per campaign, last 30 days.
SELECT day, campaign,
  SUM(CASE kind WHEN 'visit' THEN n ELSE 0 END) AS visits,
  SUM(CASE kind WHEN 'download' THEN n ELSE 0 END) AS downloads
FROM clicks WHERE day > date('now', '-30 days')
GROUP BY day, campaign ORDER BY day DESC, downloads DESC;

-- Where people stop in setup, last 30 days. Steps are numbered per version, -1 is no step reported.
-- Ignore versions that predate onboardingDone.
SELECT first_version AS version, platform, furthest_step, COUNT(*) AS installs
FROM install_facts WHERE onboarded = 0 AND first_day >= date('now', '-30 days')
GROUP BY first_version, platform, furthest_step ORDER BY first_version DESC, platform, furthest_step;

-- Which AI apps get connected.
SELECT substr(c.key, 13) AS client, COUNT(DISTINCT p.id) AS installs
FROM pings p, json_each(p.funnel) c
WHERE p.app = 'ata' AND c.key LIKE 'aiConnected.%' AND c.value > 0
GROUP BY client ORDER BY installs DESC, client;
