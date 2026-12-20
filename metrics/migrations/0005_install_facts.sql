-- One row per Ata install: when it first reported, and how far it has got.
-- "Installs" are devices that said yes to sharing, not downloads (see clicks).
-- first_version is the version on that first ping (SQLite takes a bare column
-- from the row MIN picked). Setup steps are numbered per version, and versions
-- that never send onboardingDone must not be read as people who gave up.
CREATE VIEW install_facts AS
WITH first AS (
  SELECT id, MIN(day) AS first_day, version AS first_version
  FROM pings WHERE app = 'ata' GROUP BY id
)
SELECT p.id AS id,
  f.first_day AS first_day,
  f.first_version AS first_version,
  MAX(p.platform) AS platform,
  COALESCE(MAX(p.campaign), '(none)') AS campaign,
  -- -1: no step ever reported. 0 is the first step.
  MAX(COALESCE(json_extract(p.funnel, '$.onboardingStep'), -1)) AS furthest_step,
  MAX(COALESCE(json_extract(p.funnel, '$.onboardingDone'), 0) > 0) AS onboarded,
  MAX(COALESCE(json_extract(p.funnel, '$.firstTranscript'), 0) > 0) AS first_transcript,
  MAX(COALESCE(json_extract(p.funnel, '$.accountCreated'), 0) > 0) AS account,
  MAX(EXISTS (
    SELECT 1 FROM json_each(p.funnel) c WHERE c.key LIKE 'aiConnected.%' AND c.value > 0
  )) AS ai_connected,
  MAX(COALESCE(json_extract(p.funnel, '$.agentFirstCall'), 0) > 0) AS agent_called,
  -- Seen at all in days 7 to 13. The Mac app is a login item, so this is mostly
  -- "still installed"; d7_recording is the one that means still used.
  MAX(p.day >= date(f.first_day, '+7 days') AND p.day < date(f.first_day, '+14 days')) AS d7_alive,
  MAX(p.day >= date(f.first_day, '+7 days') AND p.day < date(f.first_day, '+14 days')
      AND p.meetings > 0) AS d7_recording
FROM pings p JOIN first f ON f.id = p.id
WHERE p.app = 'ata'
GROUP BY p.id;
