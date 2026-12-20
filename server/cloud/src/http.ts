/** Thrown anywhere below a route; index.ts turns it into the response. */
export class HttpError extends Error {
  constructor(readonly code: string, readonly status: number, readonly extra: Record<string, unknown> = {}) {
    super(code);
  }
}

export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      // Answers carry tokens and meeting text: no cache keeps a copy.
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });

export const fail = (code: string, status: number, extra: Record<string, unknown> = {}) =>
  json({ ok: false, error: code, ...extra }, status);

/** The JSON body, read no further than `maxBytes`. */
export async function readJson(request: Request, maxBytes: number): Promise<unknown> {
  const tooLarge = () => new HttpError("payload_too_large", 413);
  if (Number(request.headers.get("Content-Length") ?? 0) > maxBytes) throw tooLarge();
  if (!request.body) throw new HttpError("bad_request", 400);

  // Content-Length can be absent or wrong, so the bytes are counted as they arrive.
  const decoder = new TextDecoder("utf-8", { fatal: true });
  const reader = (request.body as ReadableStream<Uint8Array>).getReader();
  let text = "";
  let size = 0;
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > maxBytes) {
        await reader.cancel();
        throw tooLarge();
      }
      text += decoder.decode(value, { stream: true });
    }
    return JSON.parse(text + decoder.decode());
  } catch (e) {
    if (e instanceof HttpError) throw e;
    throw new HttpError("bad_request", 400);
  }
}
