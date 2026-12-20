// Random ids, hashes and the little encryption the database needs.

const utf8 = new TextEncoder();

const base64 = (b: Uint8Array) => btoa(String.fromCharCode(...b));
const fromBase64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
export const base64url = (b: Uint8Array) => base64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
export const fromBase64url = (s: string) => fromBase64(s.replace(/-/g, "+").replace(/_/g, "/"));
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");

export const sha256Hex = async (s: string) => hex(await crypto.subtle.digest("SHA-256", utf8.encode(s)));

const DEVICE_TOKEN = /^ata_dt_[A-Za-z0-9_-]{43}$/;
/** 256 random bits. */
export const newSecret = () => base64url(crypto.getRandomValues(new Uint8Array(32)));
export const newDeviceToken = () => `ata_dt_${newSecret()}`;

/** The device token of a request, if it looks like one. Other tokens never reach the database. */
export function deviceToken(request: Request): string | null {
  const token = /^Bearer +(\S+)$/i.exec(request.headers.get("Authorization") ?? "")?.[1];
  return token && DEVICE_TOKEN.test(token) ? token : null;
}

const BASE62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

/** 'u_' and 22 base62 characters, 131 bits. The OAuth library forbids ':' in a user id. */
export function newUserId(): string {
  let id = "";
  while (id.length < 22) {
    // 248 is the largest multiple of 62 in a byte: above it, some letters would be likelier.
    for (const b of crypto.getRandomValues(new Uint8Array(32))) if (b < 248 && id.length < 22) id += BASE62[b % 62];
  }
  return `u_${id}`;
}

/** Six digits, each code as likely as any other. */
export function newEmailCode(): string {
  const top = Math.floor(2 ** 32 / 1_000_000) * 1_000_000;
  for (;;) {
    const [n] = crypto.getRandomValues(new Uint32Array(1));
    if (n < top) return String(n % 1_000_000).padStart(6, "0");
  }
}

export async function hmacHex(key: string, message: string): Promise<string> {
  // A missing secret must stop sign-in, not make every code guessable.
  if (!key || key.length < 32) throw new Error("CODE_PEPPER is not set");
  const k = await crypto.subtle.importKey("raw", utf8.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", k, utf8.encode(message)));
}

export function sameText(a: string, b: string): boolean {
  const [x, y] = [utf8.encode(a), utf8.encode(b)];
  return x.byteLength === y.byteLength && crypto.subtle.timingSafeEqual(x, y);
}

const dataKey = (key: string) =>
  crypto.subtle.importKey("raw", fromBase64(key), "AES-GCM", false, ["encrypt", "decrypt"]);

/** Encrypts for one place (`context`): a value copied into another user's row doesn't open there. */
export async function seal(key: string, context: string, plain: string): Promise<string> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const box = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: utf8.encode(context) }, await dataKey(key), utf8.encode(plain));
  const out = new Uint8Array(iv.length + box.byteLength);
  out.set(iv);
  out.set(new Uint8Array(box), iv.length);
  return base64(out);
}

/** Null when it can't be opened, as after DATA_KEY changes. */
export async function open(key: string, context: string, sealed: string): Promise<string | null> {
  try {
    const bytes = fromBase64(sealed);
    const plain = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: bytes.subarray(0, 12), additionalData: utf8.encode(context) },
      await dataKey(key), bytes.subarray(12));
    return new TextDecoder().decode(plain);
  } catch {
    return null;
  }
}
