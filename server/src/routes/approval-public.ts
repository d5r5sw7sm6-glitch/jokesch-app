import type { FastifyInstance, FastifyReply } from "fastify";
import type { AppUser, Login } from "../auth.js";
import type { Db } from "../db.js";
import { esc } from "../html.js";
import type { News } from "../news.js";
import { accountOf, canApprove, decide, durationText, dateText, findEntry, openFor, OvertimeError, type OvertimeRow } from "../overtime.js";
import { facts } from "../overtime-mail.js";
import { decisionBody } from "./overtime.js";
import { html, webLogin } from "./web-pages.js";

const COOKIE = "jk_freigabe";
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const statusText = { offen: "Offen", freigegeben: "Freigegeben", abgelehnt: "Abgelehnt" };

/**
 * Freigabe im Browser, erreichbar über den Link in der E-Mail: /freigabe/<Antrag>.
 * Der Link allein gibt nichts frei: Es braucht die Anmeldung mit dem App-Konto und einen Klick auf den Knopf.
 */
export function approvalPages(app: FastifyInstance, db: Db, login: Login, news: News, publicUrl?: string) {
  const { user, loginForm, logout } = webLogin(app, db, login, {
    base: "/freigabe", cookie: COOKIE, publicUrl, next: (s) => (UUID.test(s) ? s : ""),
  });

  const forbidden = (reply: FastifyReply, u: AppUser) => html(reply, 403, "Kein Zugriff", `<h1>Kein Zugriff</h1>
<p>Das Konto von ${esc(u.displayName)} darf keine Anträge freigeben.</p>${logout}`);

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
