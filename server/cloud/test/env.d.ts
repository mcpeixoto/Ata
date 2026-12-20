type AtaEnv = import("../src/env").Env;

declare namespace Cloudflare {
  interface Env extends AtaEnv {
    TEST_MIGRATIONS: import("@cloudflare/vitest-plugin").D1Migration[];
    /** src/, path to content. */
    SOURCES: Record<string, string>;
    CONTRACT_FIXTURES: string;
  }
}
