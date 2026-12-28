import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { LOGIN_BODY_LIMIT, userForToken, type AppUser, type Login } from "../auth.js";
import type { Db } from "../db.js";
import { esc } from "../html.js";
import { sha256 } from "../password.js";
import type { CodeSource } from "../two-factor.js";

/** Seiten des App-Servers im Browser: gemeinsames Aussehen und Anmeldung mit dem App-Konto */

function page(title: string, body: string, css = "") {
  return `<!doctype html><html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>${esc(title)}</title><style>
:root{color-scheme:light dark;--bg:light-dark(#f4f5f7,#0a0a0b);--card:light-dark(#fff,#18181b);--ink:light-dark(#0a0a0b,#f4f5f7);--mute:light-dark(#575d66,#a9aeb6);--line:light-dark(#d9dce0,#2f2f34);--ok:light-dark(#1b7a45,#5fcf92);--no:light-dark(#b3372b,#ff8d80);--link:light-dark(#1c74b3,#4fa8e4)}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.5 Poppins,system-ui,-apple-system,sans-serif}
main{max-width:520px;margin:0 auto;padding:32px 16px}h1{font-size:26px;line-height:1.2;margin:0 0 6px}p{margin:0 0 14px}.muted{color:var(--mute)}
.card{background:var(--card);border:1px solid var(--line);border-radius:20px;padding:6px 18px;margin:18px 0}
dl{margin:0}dl div,a.row{display:flex;justify-content:space-between;gap:16px;padding:12px 0;border-top:1px solid var(--line)}dl div:first-child,a.row:first-child{border:0}dt{color:var(--mute)}dd{margin:0;text-align:right;overflow-wrap:anywhere}
a{color:var(--link)}a.row{color:inherit;text-decoration:none}label{display:block;margin:14px 0 6px;color:var(--mute)}
input,textarea{width:100%;padding:13px;border-radius:14px;border:1px solid var(--line);background:var(--card);color:inherit;font:inherit}
button{width:100%;min-height:50px;border:0;border-radius:25px;background:#1c74b3;color:#fff;font:600 17px Poppins,system-ui,sans-serif;cursor:pointer;margin-top:14px}
button.plain{background:none;border:1px solid var(--line);color:inherit}details{margin-top:12px}summary{cursor:pointer;padding:12px 0;color:var(--link)}
.err,.abgelehnt{color:var(--no)}.freigegeben{color:var(--ok)}${css}</style></head><body><main>${body}</main></body></html>`;
}

export const html = (reply: FastifyReply, code: number, title: string, body: string, css?: string) =>
  reply.code(code).type("text/html").header("cache-control", "no-store").header("x-frame-options", "DENY")
    .header("referrer-policy", "same-origin").send(page(title, body, css));

/** Anmeldung unter `base`: Das Cookie gilt nur dort. `next` prüft, wohin es nach der Anmeldung geht (leer = `base`). */
export function webLogin(app: FastifyInstance, db: Db, login: Login, o: {
  base: string;
  cookie: string;
  publicUrl?: string;
  next: (value: string) => string;
}) {
  const token = (req: FastifyRequest) =>
    (req.headers.cookie ?? "").split(/;\s*/).find((c) => c.startsWith(`${o.cookie}=`))?.slice(o.cookie.length + 1) ?? "";
  const user = async (req: FastifyRequest): Promise<AppUser | null> => {
    const t = token(req);
    const u = t ? await userForToken(db, t) : undefined;
    return u?.active ? u : null;
  };
  const cookie = (value: string, maxAge: number) =>
    `${o.cookie}=${value}; Path=${o.base}; HttpOnly; SameSite=Lax; Max-Age=${maxAge}${o.publicUrl?.startsWith("https:") ? "; Secure" : ""}`;

  /** `codeFor`: Es fehlt der Code. Der Name bleibt stehen, das Passwort wird nie zurückgeschickt. */
  const loginForm = (reply: FastifyReply, next: string, error = "", code = 200, codeFor?: { username: string; source: CodeSource }) => html(reply, code, "Anmelden", `<h1>Anmelden</h1>
<p class="muted">Bitte melde dich mit deinem Konto der Jokesch-App an.</p>${error ? `<p class="err" role="alert">${esc(error)}</p>` : ""}
<form method="post" action="${o.base}/anmelden"><input type="hidden" name="next" value="${esc(next)}">
<label for="u">Benutzername</label><input id="u" name="username" value="${esc(codeFor?.username ?? "")}" required autocapitalize="none" autocomplete="username">
<label for="p">Passwort</label><input id="p" name="password" type="password" required autocomplete="current-password">
${codeFor ? `<label for="c">${codeFor.source === "own" ? "Code aus deiner Authenticator-App" : "Code von einem Administrator"}</label>
<input id="c" name="code" required autocomplete="one-time-code">` : ""}
<button type="submit">Anmelden</button></form>`);

  app.post<{ Body: { username?: string; password?: string; code?: string; next?: string } }>(`${o.base}/anmelden`, { bodyLimit: LOGIN_BODY_LIMIT }, async (req, reply) => {
    const { username, password, code, next } = req.body ?? {};
    const name = String(username ?? "").trim();
    const r = await login(name, String(password ?? ""), req.ip, String(code ?? ""));
    const target = o.next(String(next));
    if (!r.ok) {
      return loginForm(reply, target, r.error, r.status, r.codeRequired && { username: name, source: r.codeRequired });
    }
    return reply.header("set-cookie", cookie(r.token, 90 * 86_400)).redirect(target ? `${o.base}/${target}` : o.base, 303);
  });

  app.post(`${o.base}/abmelden`, async (req, reply) => {
    await db.query("DELETE FROM sessions WHERE token_hash = $1", [sha256(token(req))]);
    return reply.header("set-cookie", cookie("", 0)).redirect(o.base, 303);
  });

  const logout = `<form method="post" action="${o.base}/abmelden"><button class="plain" type="submit">Abmelden</button></form>`;
  return { user, loginForm, logout };
}
