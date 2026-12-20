import type { EmailSender } from "./email";
import type { JWTVerifyGetKey } from "jose";

export interface Env {
  DB: D1Database;
  OAUTH_KV: KVNamespace;
  LIMITER_IP?: RateLimit;
  LIMITER_AUTH?: RateLimit;
  LIMITER_USER?: RateLimit;
  ISSUER: string;
  MCP_RESOURCE: string;
  /** Comma-separated: the app's bundle id and the Services ID. */
  APPLE_AUDIENCES: string;
  APPLE_SERVICES_ID: string;
  APPLE_TEAM_ID: string;
  APPLE_KEY_ID: string;
  EMAIL_FROM?: string;
  EMAIL?: SendEmail;
  SMTP_HOST?: string;
  SMTP_PORT?: string;
  SMTP_USER?: string;
  // Secrets (`wrangler secret put`), not vars.
  SMTP_PASSWORD?: string;
  APPLE_PRIVATE_KEY?: string;
  CODE_PEPPER: string;
  DATA_KEY: string;
}

/** What tests replace: the clock and everything that leaves the Worker. */
export interface Deps {
  /** Epoch milliseconds. */
  now(): number;
  /** Null when this deployment has no way to send mail. */
  email(env: Env): EmailSender | null;
  /** Apple's public keys, for checking identity tokens. */
  appleKeys(): JWTVerifyGetKey;
  fetch: typeof fetch;
}
