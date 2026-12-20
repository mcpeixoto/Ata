import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import fs from "node:fs";
import path from "node:path";
import { defineConfig } from "vitest/config";

// Tests run inside workerd, with no file system: what they read from disk comes as bindings.
const src = path.join(import.meta.dirname, "src");
const sources = Object.fromEntries(
  (fs.readdirSync(src, { recursive: true }) as string[]).filter((f) => f.endsWith(".ts"))
    .map((f) => [f, fs.readFileSync(path.join(src, f), "utf8")]),
);

export default defineConfig({
  plugins: [
    cloudflareTest(async () => ({
      wrangler: { configPath: "./wrangler.toml" },
      miniflare: {
        bindings: {
          TEST_MIGRATIONS: await readD1Migrations(path.join(import.meta.dirname, "migrations")),
          SOURCES: sources,
          CONTRACT_FIXTURES: fs.readFileSync(path.join(import.meta.dirname, "../../Tests/Fixtures/agent-contract.json"), "utf8"),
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
