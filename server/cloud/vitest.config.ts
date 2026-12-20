import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import path from "node:path";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [
    cloudflareTest(async () => ({
      wrangler: { configPath: "./wrangler.toml" },
      miniflare: {
        bindings: {
          TEST_MIGRATIONS: await readD1Migrations(path.join(import.meta.dirname, "migrations")),
          // wrangler.toml carries placeholders and deploy values; tests pin their own.
          ISSUER: "https://cloud.test",
          MCP_RESOURCE: "https://cloud.test/mcp",
          APPLE_AUDIENCES: "ai.interactive.ata,ai.interactive.ata.web",
          APPLE_SERVICES_ID: "ai.interactive.ata.web",
          APPLE_TEAM_ID: "TEAM000000",
          APPLE_KEY_ID: "KEY0000000",
          // Nothing here is a real secret. No SMTP password: the real Worker sends no mail in tests.
          APPLE_PRIVATE_KEY: "",
          CODE_PEPPER: "00".repeat(32),
          DATA_KEY: Buffer.alloc(32, 7).toString("base64"),
        },
      },
    })),
  ],
  test: { setupFiles: ["./test/apply-migrations.ts"] },
});
