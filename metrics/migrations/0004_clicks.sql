-- Landing page visits and downloads per campaign, counted by the website's own
-- server (POST /v1/click). Totals only: no visitor, no address, no row per click.
CREATE TABLE clicks (
  day      TEXT NOT NULL,                -- yyyy-mm-dd, UTC
  campaign TEXT NOT NULL,                -- slug, starts with a letter
  kind     TEXT NOT NULL,                -- visit | download
  country  TEXT NOT NULL DEFAULT '??',
  n        INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (day, campaign, kind, country)
);
