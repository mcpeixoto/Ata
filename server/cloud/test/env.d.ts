type AtaEnv = import("../src/env").Env;

declare namespace Cloudflare {
  interface Env extends AtaEnv {
    TEST_MIGRATIONS: import("@cloudflare/vitest-plugin").D1Migration[];
  }
}
