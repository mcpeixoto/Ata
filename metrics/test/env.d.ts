declare namespace Cloudflare {
  interface Env {
    DB: D1Database;
    CLICK_TOKEN: string;
    REPORT_TOKEN: string;
    TEST_MIGRATIONS: import("@cloudflare/vitest-plugin").D1Migration[];
  }
}

declare module "*?raw" {
  const text: string;
  export default text;
}
