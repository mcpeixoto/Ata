// GET /v1/report: the four campaign and funnel tables, as JSON or plain HTML.

/** The same statements as in queries.sql, which report.sh runs. A test keeps the two equal. */
export const REPORT = {
  funnel: {
    title: "Funnel by first-seen week, version, platform and campaign",
    sql: `SELECT strftime('%Y-W%W', first_day) AS week, first_version AS version, platform, campaign,
  COUNT(*) AS installs, SUM(onboarded) AS onboarded, SUM(first_transcript) AS first_transcript,
  SUM(account) AS account, SUM(ai_connected) AS ai_connected, SUM(agent_called) AS agent_called,
  SUM(first_day <= date('now', '-14 days')) AS d7_eligible,
  SUM(d7_alive AND first_day <= date('now', '-14 days')) AS d7_alive,
  SUM(d7_recording AND first_day <= date('now', '-14 days')) AS d7_recording
FROM install_facts WHERE first_day >= date('now', '-56 days')
GROUP BY week, first_version, platform, campaign ORDER BY week DESC, installs DESC`,
  },
  clicks: {
    title: "Landing visits and downloads by campaign, last 30 days",
    sql: `SELECT day, campaign,
  SUM(CASE kind WHEN 'visit' THEN n ELSE 0 END) AS visits,
  SUM(CASE kind WHEN 'download' THEN n ELSE 0 END) AS downloads
FROM clicks WHERE day > date('now', '-30 days')
GROUP BY day, campaign ORDER BY day DESC, downloads DESC`,
  },
  dropoff: {
    title: "Furthest setup step of installs that have not finished, last 30 days",
    sql: `SELECT first_version AS version, platform, furthest_step, COUNT(*) AS installs
FROM install_facts WHERE onboarded = 0 AND first_day >= date('now', '-30 days')
GROUP BY first_version, platform, furthest_step ORDER BY first_version DESC, platform, furthest_step`,
  },
  clients: {
    title: "AI apps connected",
    sql: `SELECT substr(c.key, 13) AS client, COUNT(DISTINCT p.id) AS installs
FROM pings p, json_each(p.funnel) c
WHERE p.app = 'ata' AND c.key LIKE 'aiConnected.%' AND c.value > 0
GROUP BY client ORDER BY installs DESC, client`,
  },
} as const;

type Row = Record<string, unknown>;
type Name = keyof typeof REPORT;
const NAMES = Object.keys(REPORT) as Name[];

const ENTITIES: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const escape = (v: unknown) => String(v ?? "").replace(/[&<>"']/g, (c) => ENTITIES[c]);

function table(title: string, rows: Row[]): string {
  const heading = `<h2>${escape(title)}</h2>`;
  if (!rows.length) return `${heading}<table><tr><td>No rows</td></tr></table>`;
  const cols = Object.keys(rows[0]);
  const head = cols.map((c) => `<th>${escape(c)}</th>`).join("");
  const body = rows.map((r) => `<tr>${cols.map((c) => `<td>${escape(r[c])}</td>`).join("")}</tr>`).join("\n");
  return `${heading}<table><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table>`;
}

export function html(data: Record<Name, Row[]>): string {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Ata metrics</title>
<style>body{font:14px system-ui;margin:24px}table{border-collapse:collapse}th,td{border:1px solid #ccc;padding:4px 8px;text-align:left}</style>
</head><body><h1>Ata metrics</h1>
${NAMES.map((n) => table(REPORT[n].title, data[n])).join("\n")}
</body></html>`;
}

export async function report(db: D1Database, asHTML: boolean): Promise<Response> {
  const results = await db.batch<Row>(NAMES.map((n) => db.prepare(REPORT[n].sql)));
  const data = Object.fromEntries(NAMES.map((n, i) => [n, results[i].results])) as Record<Name, Row[]>;
  const headers = { "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" };
  if (!asHTML) return Response.json(data, { headers });
  return new Response(html(data), {
    headers: {
      ...headers,
      "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'",
    },
  });
}
