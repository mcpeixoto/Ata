// The browser pages of connecting an AI app: sign in, then allow. No scripts. The wording is
// a draft for the owner to approve before launch.

import type { ConsentDescription } from "@cloudflare/workers-oauth-provider";

const EN = {
  lang: "en",
  signInTitle: "Sign in to Ata",
  signInIntro: "Use the same account as in the Ata app, to choose whether an AI app can read your meetings.",
  apple: "Continue with Apple",
  or: "or",
  email: "Email",
  sendCode: "Send me a code",
  codeTitle: "Check your email",
  codeIntro: (email: string) => `We sent a six-digit code to <strong>${email}</strong>. It works for 10 minutes.`,
  code: "Code",
  signIn: "Sign in",
  otherEmail: "Use another email",
  consentTitle: (name: string) => `Let ${name} read your meetings?`,
  byDomain: (domain: string) => `This app is published by <strong>${domain}</strong>.`,
  unverified: "This app registered itself, so its name is not verified.",
  sentTo: (host: string) => `Access will be sent to <strong>${host}</strong>.`,
  loopback: "This gives access to an app running on your computer. Continue only if you just started this from that app.",
  willRead: "It will be able to read, in the meetings you sync:",
  reads: ["titles, dates and how long they lasted", "the names of the people in them", "summaries and your notes", "the full transcripts"],
  never: "It can't change or delete anything. It never gets audio or voice prints.",
  revoke: "You can disconnect it at any time in Ata.",
  allow: "Allow",
  deny: "Don't allow",
  signedInAs: (who: string) => `Signed in as ${who}.`,
  appleAccount: "your Apple account",
  switch: "Use another account",
  errorTitle: "That didn't work",
  errors: {
    expired: "This page expired or was already used. Go back to the AI app and connect again.",
    invalid_code: "That code isn't right. Check the last email we sent you.",
    code_expired: "That code expired. Ask for a new one.",
    too_many_attempts: "Too many wrong codes. Ask for a new one.",
    rate_limited: "Too many tries. Wait a few minutes and try again.",
    locked: "Too many wrong codes for this address. Try again tomorrow.",
    email_unavailable: "Signing in by email isn't available right now. Try again later.",
    email: "That doesn't look like an email address.",
    apple: "Apple didn't confirm the sign-in. Try again.",
    apple_unavailable: "Signing in with Apple isn't available. Go back and use your email.",
    app: "This AI app's request isn't valid, so nothing was shared.",
  },
};

const PT: typeof EN = {
  lang: "pt",
  signInTitle: "Entrar na Ata",
  signInIntro: "Usa a mesma conta da app Ata, para escolheres se uma app de IA pode ler as tuas reuniões.",
  apple: "Continuar com a Apple",
  or: "ou",
  email: "Email",
  sendCode: "Enviar código",
  codeTitle: "Vê o teu email",
  codeIntro: (email) => `Enviámos um código de seis dígitos para <strong>${email}</strong>. Funciona durante 10 minutos.`,
  code: "Código",
  signIn: "Entrar",
  otherEmail: "Usar outro email",
  consentTitle: (name) => `Deixar ${name} ler as tuas reuniões?`,
  byDomain: (domain) => `Esta app é publicada por <strong>${domain}</strong>.`,
  unverified: "Esta app registou-se a si própria, por isso o nome não está verificado.",
  sentTo: (host) => `O acesso será enviado para <strong>${host}</strong>.`,
  loopback: "Isto dá acesso a uma app a correr no teu computador. Continua só se acabaste de começar isto nessa app.",
  willRead: "Vai poder ler, nas reuniões que sincronizas:",
  reads: ["títulos, datas e duração", "os nomes das pessoas", "resumos e as tuas notas", "as transcrições completas"],
  never: "Não pode alterar nem apagar nada. Nunca recebe áudio nem impressões de voz.",
  revoke: "Podes desligá-la quando quiseres, na Ata.",
  allow: "Permitir",
  deny: "Não permitir",
  signedInAs: (who) => `Sessão iniciada como ${who}.`,
  appleAccount: "a tua conta Apple",
  switch: "Usar outra conta",
  errorTitle: "Não funcionou",
  errors: {
    expired: "Esta página expirou ou já foi usada. Volta à app de IA e liga outra vez.",
    invalid_code: "O código não está certo. Vê o último email que te enviámos.",
    code_expired: "O código expirou. Pede um novo.",
    too_many_attempts: "Demasiados códigos errados. Pede um novo.",
    rate_limited: "Demasiadas tentativas. Espera uns minutos e tenta outra vez.",
    locked: "Demasiados códigos errados para este endereço. Tenta outra vez amanhã.",
    email_unavailable: "Entrar por email não está disponível neste momento. Tenta mais tarde.",
    email: "Isso não parece um endereço de email.",
    apple: "A Apple não confirmou a entrada. Tenta outra vez.",
    apple_unavailable: "Entrar com a Apple não está disponível. Volta atrás e usa o teu email.",
    app: "O pedido desta app de IA não é válido, por isso nada foi partilhado.",
  },
};

export type PageError = keyof typeof EN.errors;
export type Strings = typeof EN;

export const stringsFor = (request: Request): Strings =>
  /^\s*pt\b/i.test(request.headers.get("Accept-Language") ?? "") ? PT : EN;

/** Names, hosts and addresses come from strangers: everything goes through here. */
const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

const STYLE = `body{font:16px/1.5 -apple-system,system-ui,sans-serif;max-width:26rem;margin:3rem auto;padding:0 1.25rem;color:#1c1c1e;background:#fff}
h1{font-size:1.5rem;line-height:1.25}.muted{color:#636366;font-size:.9rem}.warn{border-left:3px solid #b3261e;padding-left:.75rem}
input[type=email],input[type=text]{display:block;width:100%;box-sizing:border-box;font:inherit;padding:.6rem;margin:.25rem 0 .75rem;border:1px solid #8e8e93;border-radius:8px;background:transparent;color:inherit}
button,.button{display:block;width:100%;box-sizing:border-box;font:inherit;font-weight:600;text-align:center;text-decoration:none;padding:.65rem;margin:.5rem 0;border:1px solid #1c1c1e;border-radius:8px;background:#1c1c1e;color:#fff;cursor:pointer}
button.plain{background:transparent;color:inherit}button.link{border:0;padding:0;margin:0;width:auto;display:inline;background:none;color:inherit;font-weight:400;text-decoration:underline}
@media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#f2f2f7}.muted{color:#aeaeb2}button,.button{background:#f2f2f7;color:#1c1c1e;border-color:#f2f2f7}}`;

const page = (t: Strings, title: string, body: string) => `<!doctype html>
<html lang="${t.lang}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title} · Ata</title><style>${STYLE}</style></head><body><h1>${title}</h1>${body}</body></html>`;

const problem = (t: Strings, error?: PageError) => (error ? `<p class="warn" role="alert">${t.errors[error]}</p>` : "");
const hidden = (name: string, value: string) => `<input type="hidden" name="${name}" value="${esc(value)}">`;

export const signInPage = (t: Strings, flow: string, withApple: boolean, error?: PageError) => page(t, t.signInTitle, `
<p>${t.signInIntro}</p>${problem(t, error)}
${withApple ? `<a class="button" href="/auth/apple/start?flow=${encodeURIComponent(flow)}">${t.apple}</a>
<p class="muted">${t.or}</p>` : ""}
<form method="post" action="/auth/email/start">${hidden("flow", flow)}
<label>${t.email}<input type="email" name="email" autocomplete="email" required maxlength="254"></label>
<button${withApple ? ' class="plain"' : ""}>${t.sendCode}</button></form>`);

export const codePage = (t: Strings, flow: string, email: string, error?: PageError) => page(t, t.codeTitle, `
<p>${t.codeIntro(esc(email))}</p>${problem(t, error)}
<form method="post" action="/auth/email/verify">${hidden("flow", flow)}${hidden("email", email)}
<label>${t.code}<input type="text" name="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" maxlength="6" required autofocus></label>
<button>${t.signIn}</button></form>
<form method="post" action="/auth/email/start">${hidden("flow", flow)}<button class="link">${t.otherEmail}</button></form>`);

export function consentPage(
  t: Strings, d: ConsentDescription, o: { handle: string; user: string; userHint: string | null; returnTo: string },
): string {
  return page(t, t.consentTitle(esc(d.clientName)), `
<p>${d.clientDomain ? t.byDomain(esc(d.clientDomain)) : t.unverified} ${t.sentTo(esc(d.redirectHost))}</p>
${d.redirectIsLoopback ? `<p class="warn"><strong>${t.loopback}</strong></p>` : ""}
<p>${t.willRead}</p><ul>${t.reads.map((r) => `<li>${r}</li>`).join("")}</ul>
<p>${t.never} ${t.revoke}</p>
<form method="post" action="/authorize">${hidden("handle", o.handle)}${hidden("user", o.user)}
<button name="decision" value="approve">${t.allow}</button>
<button class="plain" name="decision" value="deny">${t.deny}</button></form>
<form method="post" action="/auth/switch" class="muted">${hidden("return_to", o.returnTo)}
${t.signedInAs(esc(o.userHint ?? t.appleAccount))} <button class="link">${t.switch}</button></form>`);
}

export const errorPage = (t: Strings, error: PageError) => page(t, t.errorTitle, `<p role="alert">${t.errors[error]}</p>`);
