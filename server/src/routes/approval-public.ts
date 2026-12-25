import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { LOGIN_BODY_LIMIT, userForToken, type AppUser, type Login } from "../auth.js";
import type { Db } from "../db.js";
import { esc } from "../html.js";
import type { News } from "../news.js";
import { accountOf, canApprove, decide, durationText, dateText, findEntry, openFor, OvertimeError, type OvertimeRow } from "../overtime.js";
import { facts } from "../overtime-mail.js";
import { sha256 } from "../password.js";
import type { CodeSource } from "../two-factor.js";
import { decisionBody } from "./overtime.js";

const COOKIE = "jk_freigabe";
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const statusText = { offen: "Offen", freigegeben: "Freigegeben", abgelehnt: "Abgelehnt" };

function page(title: string, body: string) {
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
.err,.abgelehnt{color:var(--no)}.freigegeben{color:var(--ok)}</style></head><body><main>${body}</main></body></html>`;
}

/**
 * Freigabe im Browser, erreichbar über den Link in der E-Mail: /freigabe/<Antrag>.
 * Der Link allein gibt nichts frei: Es braucht die Anmeldung mit dem App-Konto und einen Klick auf den Knopf.
 */
export function approvalPages(app: FastifyInstance, db: Db, login: Login, news: News, publicUrl?: string) {
  const html = (reply: FastifyReply, code: number, title: string, body: string) =>
    reply.code(code).type("text/html").header("cache-control", "no-store").header("x-frame-options", "DENY")
      .header("referrer-policy", "same-origin").send(page(title, body));

  const token = (req: FastifyRequest) =>
    (req.headers.cookie ?? "").split(/;\s*/).find((c) => c.startsWith(`${COOKIE}=`))?.slice(COOKIE.length + 1) ?? "";
  const user = async (req: FastifyRequest): Promise<AppUser | null> => {
    const t = token(req);
    const u = t ? await userForToken(db, t) : undefined;
    return u?.active ? u : null;
  };
  const cookie = (value: string, maxAge: number) =>
    `${COOKIE}=${value}; Path=/freigabe; HttpOnly; SameSite=Lax; Max-Age=${maxAge}${publicUrl?.startsWith("https:") ? "; Secure" : ""}`;

  /** `codeFor`: Es fehlt der Code. Der Name bleibt stehen, das Passwort wird nie zurückgeschickt. */
  const loginForm = (reply: FastifyReply, next: string, error = "", code = 200, codeFor?: { username: string; source: CodeSource }) => html(reply, code, "Anmelden", `<h1>Anmelden</h1>
<p class="muted">Bitte melde dich mit deinem Konto der Jokesch-App an.</p>${error ? `<p class="err" role="alert">${esc(error)}</p>` : ""}
<form method="post" action="/freigabe/anmelden"><input type="hidden" name="next" value="${esc(next)}">
<label for="u">Benutzername</label><input id="u" name="username" value="${esc(codeFor?.username ?? "")}" required autocapitalize="none" autocomplete="username">
<label for="p">Passwort</label><input id="p" name="password" type="password" required autocomplete="current-password">
${codeFor ? `<label for="c">${codeFor.source === "own" ? "Code aus deiner Authenticator-App" : "Code von einem Administrator"}</label>
<input id="c" name="code" required autocomplete="one-time-code">` : ""}
<button type="submit">Anmelden</button></form>`);

  const forbidden = (reply: FastifyReply, u: AppUser) => html(reply, 403, "Kein Zugriff", `<h1>Kein Zugriff</h1>
<p>Das Konto von ${esc(u.displayName)} darf keine Anträge freigeben.</p>${logout}`);
  const logout = `<form method="post" action="/freigabe/abmelden"><button class="plain" type="submit">Abmelden</button></form>`;

  const title = (e: OvertimeRow) => `${e.kind === "freizeit" ? "Freizeit" : "Überstunden"} von ${e.userName}`;

  async function entryPage(reply: FastifyReply, u: AppUser, id: string, error = "", code = 200) {
    const e = await findEntry(db, id);
    if (e.kind === "anfangsstand" || e.createdById !== e.userId || e.leaveRequestId) throw new OvertimeError(404, "Eintrag nicht gefunden");
    const { balance } = await accountOf(db, e.userId);
    const own = e.userId === u.id && u.role !== "admin";
    const enough = e.kind !== "freizeit" || e.minutes <= balance;
    const action = `<form method="post" action="/freigabe/${e.id}"><input type="hidden" name="version" value="${e.version}">`;
    const state = e.status !== "offen"
      ? `<p class="${e.status}" role="status"><b>${statusText[e.status]}</b>${e.decidedByName ? ` von ${esc(e.decidedByName)}` : ""}${e.rejectReason ? `<br>Grund: ${esc(e.rejectReason)}` : ""}</p>`
      : own ? `<p>Eigene Einträge muss jemand anderes freigeben.</p>`
      : `${enough ? `${action}<button name="status" value="freigegeben">Freigeben</button></form>` : `<p class="err">Der Stand reicht für diese Freizeit nicht aus.</p>`}
<details${error ? " open" : ""}><summary>Ablehnen</summary>${action}<label for="r">Grund, den der Mitarbeiter sieht</label>
<textarea id="r" name="reason" rows="3" maxlength="500" required></textarea><button class="plain" name="status" value="abgelehnt">Ablehnen</button></form></details>`;
    return html(reply, code, title(e), `<h1>${esc(title(e))}</h1>${error ? `<p class="err" role="alert">${esc(error)}</p>` : ""}
<div class="card"><dl>${facts(e, balance).map(([k, v]) => `<div><dt>${esc(k)}</dt><dd>${esc(v)}</dd></div>`).join("")}</dl></div>
${state}<p style="margin-top:22px"><a href="/freigabe">Alle offenen Anträge</a></p>`);
  }

  const failed = (reply: FastifyReply, e: unknown) => {
    if (!(e instanceof OvertimeError)) throw e;
    return html(reply, e.status, "Nicht möglich", `<h1>Nicht möglich</h1><p>${esc(e.message)}</p><p><a href="/freigabe">Alle offenen Anträge</a></p>`);
  };

  app.get("/freigabe", async (req, reply) => {
    const u = await user(req);
    if (!u) return loginForm(reply, "");
    if (!canApprove(u)) return forbidden(reply, u);
    const open = await openFor(db, u);
    return html(reply, 200, "Offene Anträge", `<h1>Offene Anträge</h1>${open.length
      ? `<div class="card">${open.map((e) => `<a class="row" href="/freigabe/${e.id}"><span>${esc(title(e))}</span><span>${durationText(e.minutes)}<br><span class="muted">${dateText(e.date)}</span></span></a>`).join("")}</div>`
      : `<p class="muted">Alles erledigt. Es wartet kein Antrag.</p>`}${logout}`);
  });

  app.post<{ Body: { username?: string; password?: string; code?: string; next?: string } }>("/freigabe/anmelden", { bodyLimit: LOGIN_BODY_LIMIT }, async (req, reply) => {
    const { username, password, code, next } = req.body ?? {};
    const name = String(username ?? "").trim();
    const r = await login(name, String(password ?? ""), req.ip, String(code ?? ""));
    const target = UUID.test(String(next)) ? String(next) : "";
    if (!r.ok) {
      return loginForm(reply, target, r.error, r.status, r.codeRequired && { username: name, source: r.codeRequired });
    }
    return reply.header("set-cookie", cookie(r.token, 90 * 86_400)).redirect(target ? `/freigabe/${target}` : "/freigabe", 303);
  });

  app.post("/freigabe/abmelden", async (req, reply) => {
    await db.query("DELETE FROM sessions WHERE token_hash = $1", [sha256(token(req))]);
    return reply.header("set-cookie", cookie("", 0)).redirect("/freigabe", 303);
  });

  app.get<{ Params: { id: string } }>("/freigabe/:id", async (req, reply) => {
    const { id } = req.params;
    if (!UUID.test(id)) return failed(reply, new OvertimeError(404, "Eintrag nicht gefunden"));
    const u = await user(req);
    if (!u) return loginForm(reply, id);
    if (!canApprove(u)) return forbidden(reply, u);
    return entryPage(reply, u, id).catch((e) => failed(reply, e));
  });

  app.post<{ Params: { id: string } }>("/freigabe/:id", async (req, reply) => {
    const { id } = req.params;
    if (!UUID.test(id)) return failed(reply, new OvertimeError(404, "Eintrag nicht gefunden"));
    const u = await user(req);
    if (!u) return loginForm(reply, id);
    if (!canApprove(u)) return forbidden(reply, u);
    try {
      const b = decisionBody.safeParse(req.body);
      if (!b.success) return await entryPage(reply, u, id, b.error.issues[0]?.message ?? "Ungültige Eingabe", 400);
      news.overtimeDecided(await decide(db, u, id, b.data), u.id);
      return reply.redirect(`/freigabe/${id}`, 303);
    } catch (e) {
      if (e instanceof OvertimeError && e.status !== 404) return entryPage(reply, u, id, e.message, e.status);
      return failed(reply, e);
    }
  });
}
