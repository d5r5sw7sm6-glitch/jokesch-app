import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { editsCalendar, type AppUser, type Login } from "../auth.js";
import {
  bookable, bookingById, BookingError, getAbsences, getOffers, getSettings, getStaff, noteFacts, openWishes, PARTS, PLACES, placeText, toMinutes, upcomingBookings, whenText,
  type Absence, type Customer, type Hours, type Notes, type Offer, type Part, type Place, type Question, type Slot, type Staff,
} from "../booking.js";
import { cancelledMail, confirmationMail, declinedMail } from "../booking-mail.js";
import { CalendarError, TIME_ZONE } from "../calendar.js";
import { tx } from "../db.js";
import { esc } from "../html.js";
import { addDays } from "../leave-days.js";
import { announce, deliver, type BookingContext } from "./booking-public.js";
import { html, webLogin } from "./web-pages.js";

const BASE = "/terminbuchung";
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const DAYS = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"];
const partText: Record<Part, string> = { vormittag: "Vormittags", nachmittag: "Nachmittags", abend: "Abends" };
const usual: Record<Part, [string, string]> = { vormittag: ["09:00", "13:00"], nachmittag: ["13:00", "18:00"], abend: ["18:00", "20:00"] };

const CSS = `
main{max-width:760px}h2{font-size:19px;margin:34px 0 4px}h3{font-size:17px;margin:0 0 4px}.card{padding:14px 18px}.card>a.row:first-child{padding-top:0}.card>a.row:last-child{padding-bottom:0}
select,input,textarea{width:100%;padding:12px;border-radius:14px;border:1px solid var(--line);background:var(--card);color:inherit;font:inherit}
.two{display:grid;grid-template-columns:1fr 1fr;gap:0 16px;align-items:end}label.box{display:flex;gap:10px;align-items:center;color:inherit;margin:10px 0}
label.box input{width:20px;height:20px;flex:none;margin:0;accent-color:#1c74b3}.day{display:grid;grid-template-columns:150px 1fr auto 1fr;gap:10px;align-items:center;margin:6px 0}.day label.box{margin:0}
.day input[type=time]{padding:9px 10px;min-width:0}.warn{border-left:4px solid var(--no);padding:4px 0 4px 14px;margin:14px 0}.ok{color:var(--ok)}
.offer{padding:12px 0;border-top:1px solid var(--line)}.offer:first-child{border:0}.days{display:flex;flex-wrap:wrap;gap:0 20px}.away{display:flex;justify-content:space-between;align-items:center;gap:16px;padding:10px 0;border-top:1px solid var(--line)}.away:first-child{border:0}.away button{margin:0!important}
form.inline button{min-height:42px;font-size:15px;margin-top:8px;width:auto;padding:0 20px}p.back{margin:0 0 16px}ul{padding-left:20px;margin:8px 0}
@media(max-width:560px){.two{grid-template-columns:1fr}.day{grid-template-columns:1fr auto 1fr}.day label.box{grid-column:1/-1}}`;

/** Admins und Werkstattleiter mit dem Recht „Alle Termine ändern“ */
export const managesBooking = (u: AppUser) => u.role !== "projektleiter" && editsCalendar(u);

const wayText: Record<Place, string> = { showroom: "Showroom", vorort: "Vor Ort", telefon: "Telefon", video: "Video" };
type Form = Record<string, string | undefined>;
const text = (max: number, message: string) => z.string().trim().min(1, message).max(max);
const number = (min: number, max: number, what: string) =>
  z.coerce.number(`${what}: bitte eine Zahl angeben`).int().min(min, `${what}: mindestens ${min}`).max(max, `${what}: höchstens ${max}`);
const clock = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/, "Bitte eine Uhrzeit angeben");
const settingsForm = z.object({
  horizon: number(1, 60, "Tage im Voraus"), lead: number(0, 336, "Vorlauf"), cancel: number(0, 336, "Absagefrist"),
  step: z.coerce.number().refine((n) => [15, 30, 60].includes(n), "Abstand der Zeiten: 15, 30 oder 60 Minuten"),
  eveningFrom: clock, eveningTo: clock,
  mail: z.string().trim().refine((s) => !s || z.email().safeParse(s).success, "Die E-Mail-Adresse stimmt nicht"),
});
const offerForm = z.object({
  title: text(120, "Bitte einen Titel angeben"), group: z.string().trim().max(80), description: z.string().trim().max(600),
  minutes: number(5, 480, "Dauer"), buffer: number(0, 240, "Abstand"), position: number(0, 9999, "Reihenfolge"),
});

/** „Frage | Antwort | Antwort“ je Zeile; ohne Antworten schreibt der Kunde frei */
function questionsFrom(raw: string): Question[] {
  const list = raw.split(/\r?\n/).map((l) => l.split("|").map((x) => x.trim()).filter(Boolean)).filter((l) => l.length)
    .map(([frage, ...antworten]) => ({ frage: frage!, antworten }));
  if (list.length > 6) throw new BookingError(400, "Bitte höchstens 6 Rückfragen, sonst brechen Kunden ab.");
  if (list.some((q) => q.frage.length > 200 || q.antworten.length > 8 || q.antworten.some((a) => a.length > 80))) {
    throw new BookingError(400, "Rückfragen: höchstens 200 Zeichen je Frage, 8 Antworten und 80 Zeichen je Antwort.");
  }
  if (list.some((q) => q.antworten.length === 1)) throw new BookingError(400, "Rückfragen: Bitte mindestens zwei Antworten angeben oder keine.");
  if (new Set(list.map((q) => q.frage)).size < list.length) throw new BookingError(400, "Rückfragen: Eine Frage steht doppelt da.");
  return list;
}
const questionLines = (list: Question[]) => list.map((q) => [q.frage, ...q.antworten].join(" | ")).join("\n");

const date = z.string().refine((s) => /^20\d\d-\d\d-\d\d$/.test(s) && !Number.isNaN(Date.parse(s)), "Bitte ein Datum angeben");
const absenceForm = z.object({ from: date, to: date.or(z.literal("")).default(""), fromTime: clock.or(z.literal("")).default(""), toTime: clock.or(z.literal("")).default(""), note: z.string().trim().max(120) });

/** Uhrzeiten aus dem Formular; nur angekreuzte Tageszeiten zählen */
function hoursFrom(f: Form): Hours {
  const hours: Hours = {};
  for (let d = 1; d <= 7; d++) {
    for (const p of PARTS) {
      if (!f[`an_${d}_${p}`]) continue;
      const from = f[`von_${d}_${p}`] ?? "", to = f[`bis_${d}_${p}`] ?? "";
      if (![from, to].every((t) => /^([01]\d|2[0-3]):[0-5]\d$/.test(t)) || toMinutes(to) <= toMinutes(from)) {
        throw new BookingError(400, `${DAYS[d - 1]}, ${partText[p].toLowerCase()}: Das Ende muss nach dem Beginn liegen.`);
      }
      (hours[d] ??= {})[p] = [from, to];
    }
  }
  return hours;
}

/** Verwaltung im Browser mit dem Konto der Jokesch-App: Angebote, Mitarbeiter, Zeitfenster und gebuchte Termine */
export function bookingAdmin(app: FastifyInstance, login: Login, o: BookingContext) {
  const { db } = o;
  const { user, loginForm, logout } = webLogin(app, db, login, { base: BASE, cookie: "jk_termine", publicUrl: o.publicUrl, next: () => "" });
  const back = `<p class="back"><a href="${BASE}">← Terminbuchung</a></p>`;
  const send = (reply: FastifyReply, title: string, body: string, code = 200) => html(reply, code, title, body, CSS);
  const alert = (error: string) => (error ? `<p class="err" role="alert">${esc(error)}</p>` : "");

  /** Nur angemeldet und mit Recht; Fehler in Formularen erscheinen über der jeweiligen Seite */
  function route(method: "GET" | "POST", path: string, run: (r: { req: FastifyRequest; reply: FastifyReply; id: string; form: Form }) => Promise<unknown>,
    again?: (reply: FastifyReply, id: string, error: string) => Promise<unknown>) {
    app.route<{ Params: { id?: string }; Body: Form }>({
      method, url: BASE + path, handler: async (req, reply) => {
        const u = await user(req);
        if (!u) return loginForm(reply, "");
        if (!managesBooking(u)) return send(reply, "Kein Zugriff", `<h1>Kein Zugriff</h1><p>Das Konto von ${esc(u.displayName)} darf die Terminbuchung nicht verwalten.</p>${logout}`, 403);
        const id = req.params.id ?? "";
        try {
          if (id && id !== "neu" && !UUID.test(id)) throw new BookingError(404, "Diesen Eintrag gibt es nicht.");
          return await run({ req, reply, id, form: req.body ?? {} });
        } catch (e) {
          const message = e instanceof z.ZodError ? e.issues[0]!.message : e instanceof BookingError || e instanceof CalendarError ? e.message : null;
          if (message === null) throw e;
          if (again && !(e instanceof BookingError && e.status === 404)) return again(reply.code(400), id, message);
          return send(reply, "Nicht möglich", `${back}<h1>Nicht möglich</h1><p>${esc(message)}</p>`, e instanceof BookingError ? e.status : 502);
        }
      },
    });
  }

  const about = (c: Customer) => [c.address, ...c.answers.map((a) => `${a.frage} ${a.antwort}`), c.message, c.filesFolder && `Fotos und Pläne: Daten/${c.filesFolder}`]
    .filter(Boolean).map((x) => `<br>${esc(x!)}`).join("");

  // ---------- Übersicht ----------

  async function overview(reply: FastifyReply, _id = "", error = "") {
    const [s, staff, offers, bookings, wishes, users] = await Promise.all([getSettings(db), getStaff(db), getOffers(db), upcomingBookings(db), openWishes(db),
      db.query(`SELECT id, display_name AS name FROM users WHERE active AND id NOT IN (SELECT user_id FROM booking_staff) ORDER BY display_name`)]);
    const ready = new Set(staff.filter((x) => bookable(x) && Object.keys(x.hours).length).map((x) => x.userId));
    const problems = [
      ...(!o.publicUrl ? ["PUBLIC_URL fehlt auf dem Server, ohne sie gibt es keinen Link zum Absagen."] : []),
      ...(!o.mailer ? ["Es ist kein Postfach eingerichtet, Kunden bekommen keine Bestätigung."] : []),
      ...(!offers.some((x) => x.active && x.staff.some((id) => ready.has(id))) ? ["Noch ist nichts buchbar: Es fehlt ein Mitarbeiter mit Zeitfenstern und Angeboten."] : []),
    ];
    const asked = (await Promise.all(wishes.map(async (w) => {
      const free = await o.bookings.freeFor(w).then((r) => r?.staff ?? [], () => null);
      return `<div class="card"><h3>${esc(w.name)}</h3><p>${esc(whenText(w))}<br>${esc(w.offerTitle)} (${placeText[w.place]})</p>
<p class="muted"><a href="tel:${esc(w.phone.replace(/[^+\d]/g, ""))}">${esc(w.phone)}</a>, <a href="mailto:${esc(w.email)}">${esc(w.email)}</a>${about(w)}</p>
${free === null ? `<p class="err">Der Kalender antwortet gerade nicht, zusagen geht deshalb nicht.</p>` : !free.length ? `<p class="err">Zu dieser Zeit hat inzwischen niemand mehr frei.</p>`
    : `<form class="inline" method="post" action="${BASE}/anfrage/${w.id}/zusagen">${free.map((x) => `<button name="user" value="${x.userId}">Zusagen: ${esc(x.displayName)}</button> `).join("")}</form>`}
<details><summary>Ablehnen</summary><form class="inline" method="post" action="${BASE}/anfrage/${w.id}/ablehnen"><label for="n${w.id}">Nachricht an den Kunden (leer = Standardtext)</label><textarea id="n${w.id}" name="message" rows="3" maxlength="1000"></textarea><button class="plain">Ablehnen und Kunden informieren</button></form></details></div>`;
    }))).join("");
    return send(reply, "Terminbuchung", `<h1>Terminbuchung</h1>${alert(error)}
<p>Auf der Website ist die Buchung <b class="${s.enabled ? "ok" : "err"}">${s.enabled ? "eingeschaltet" : "ausgeschaltet"}</b>.</p>
${problems.map((p) => `<p class="warn">${esc(p)}</p>`).join("")}
<form class="inline" method="post" action="${BASE}/schalter"><button${s.enabled ? ' class="plain"' : ""} name="an" value="${s.enabled ? "" : "1"}">${s.enabled ? "Ausschalten" : "Einschalten"}</button></form>
${asked ? `<h2>Offene Anfragen für den Abend</h2>${asked}` : ""}
<h2>Gebuchte Termine</h2>${bookings.length ? bookings.map((b) => `<div class="card"><h3>${esc(b.name)}</h3><p>${esc(whenText(b))}<br>${esc(b.offerTitle)} (${placeText[b.place]}), ${esc(b.staffName)}</p>
<p class="muted"><a href="tel:${esc(b.phone.replace(/[^+\d]/g, ""))}">${esc(b.phone)}</a>, <a href="mailto:${esc(b.email)}">${esc(b.email)}</a>${about(b)}</p>
<details><summary>Termin absagen</summary><p>Der Termin verschwindet aus dem Firmenkalender und ${esc(b.name)} bekommt eine Absage per E-Mail.</p><form class="inline" method="post" action="${BASE}/buchung/${b.id}/absagen"><button class="plain">Absagen und Kunden informieren</button></form></details></div>`).join("")
    : `<p class="muted">Noch keine kommenden Termine.</p>`}
<p class="muted">Hier steht die gebuchte Zeit. Verschiebt ihr einen Termin im Kalender, sagt dem Kunden bitte selbst Bescheid.</p>
<h2>Mitarbeiter und Zeitfenster</h2><div class="card">${staff.map((x) => `<a class="row" href="${BASE}/mitarbeiter/${x.userId}"><span>${esc(x.displayName)}</span><span class="${ready.has(x.userId) ? "muted" : "err"}">${
      !bookable(x) ? "keine HIW-Farbe" : ready.has(x.userId) ? `${offers.filter((f) => f.staff.includes(x.userId)).length} Angebote` : "keine Zeitfenster"}</span></a>`).join("") || `<p class="muted">Noch niemand buchbar.</p>`}</div>
${users.rows.length ? `<form class="inline" method="post" action="${BASE}/mitarbeiter"><label for="user">Mitarbeiter hinzufügen</label><select id="user" name="user">${users.rows.map((x) => `<option value="${x.id}">${esc(x.name)}</option>`).join("")}</select><button class="plain">Hinzufügen</button></form>` : ""}
<h2>Beratungsangebote</h2><p class="muted">Ein Häkchen heißt: Kunden können das Angebot so buchen. Ohne Häkchen ist es ausgeblendet.</p>
<form method="post" action="${BASE}/wege"><div class="card">${offers.map((x) => `<div class="offer"><a href="${BASE}/angebot/${x.id}">${esc(x.title)}</a> <span class="muted">${x.minutes} Min.${x.active ? "" : ", ausgeblendet"}</span><div class="days">${PLACES.map((p) =>
      `<label class="box"><input type="checkbox" name="weg_${x.id}_${p}" value="1"${x.active && x.places.includes(p) ? " checked" : ""}> ${wayText[p]}</label>`).join("")}</div></div>`).join("")}</div><button>Häkchen speichern</button></form>
<p><a href="${BASE}/angebot/neu">Neues Angebot</a></p>
<h2>Regeln</h2><form method="post" action="${BASE}/regeln"><div class="two">
<div><label for="horizon">Höchstens so viele Tage im Voraus</label><input id="horizon" name="horizon" type="number" min="1" max="60" value="${s.horizonDays}"></div>
<div><label for="lead">Frühestens so viele Stunden ab jetzt</label><input id="lead" name="lead" type="number" min="0" max="336" value="${s.leadHours}"></div>
<div><label for="cancel">Online absagen bis so viele Stunden vorher</label><input id="cancel" name="cancel" type="number" min="0" max="336" value="${s.cancelHours}"></div>
<div><label for="step">Abstand der angebotenen Zeiten</label><select id="step" name="step">${[15, 30, 60].map((n) => `<option value="${n}"${n === s.stepMinutes ? " selected" : ""}>${n} Minuten</option>`).join("")}</select></div></div>
<label for="mail">Buchungen zusätzlich melden an (E-Mail, freiwillig)</label><input id="mail" name="mail" type="email" value="${esc(s.mailTo ?? "")}">
<label class="box"><input type="checkbox" name="unassigned" value="1"${s.blockUnassigned ? " checked" : ""}> Termine mit Uhrzeit, bei denen kein Mitarbeiter steht, sperren die Zeit für alle</label>
<h3 style="margin-top:22px">Abends auf Anfrage</h3><p class="muted">Kunden wünschen sich eine Zeit, ihr sagt hier zu oder ab. Kein Tag angekreuzt = aus.</p><div class="two">
<div><label for="eveningFrom">Von</label><input id="eveningFrom" name="eveningFrom" type="time" required value="${s.eveningFrom}"></div>
<div><label for="eveningTo">Bis</label><input id="eveningTo" name="eveningTo" type="time" required value="${s.eveningTo}"></div></div>
<div class="days">${DAYS.map((d, i) => `<label class="box"><input type="checkbox" name="abend_${i + 1}" value="1"${s.eveningDays.includes(i + 1) ? " checked" : ""}> ${d}</label>`).join("")}</div>
<button>Regeln speichern</button></form>
<h2>Rund um den Termin</h2><form method="post" action="${BASE}/drumherum">
${ticks("datei", "Fotos und Pläne mitschicken", "Kunden dürfen bei der Buchung bis zu 5 Dateien anhängen. Sie liegen im Projektordner unter „Daten/Website-Anfragen“.", s.filePlaces)}
${ticks("erinnerung", "Erinnerung am Tag vorher", "E-Mail 24 Stunden vor dem Termin mit Uhrzeit und Link zum Absagen. Entfällt, wenn erst kurz vorher gebucht wurde.", s.reminderPlaces)}
<h3 style="margin-top:22px">Hinweise</h3><p class="muted">Stehen in Bestätigung und Erinnerung. Leer = kein Hinweis.</p>
${PLACES.map((p) => `<label for="anfahrt_${p}">${wayText[p]}: Anfahrt und Parken</label><textarea id="anfahrt_${p}" name="anfahrt_${p}" rows="2" maxlength="500">${esc(s.notes[p]?.anfahrt ?? "")}</textarea>
<label for="vorbereitung_${p}">${wayText[p]}: Was der Kunde vorbereiten soll</label><textarea id="vorbereitung_${p}" name="vorbereitung_${p}" rows="2" maxlength="500">${esc(s.notes[p]?.vorbereitung ?? "")}</textarea>`).join("\n")}
${ticks("bewertung", "Bitte um eine Bewertung", "E-Mail am Tag danach. Sie geht nur an Kunden, die dem bei der Buchung zustimmen, und nur mit Link.", s.reviewPlaces)}
<label for="reviewUrl">Link zur Bewertung (leer = aus)</label><input id="reviewUrl" name="reviewUrl" type="url" maxlength="500" value="${esc(s.reviewUrl ?? "")}">
<button>Speichern</button></form>
<p class="muted" style="margin-top:18px">Feiertage in NRW und die Betriebsferien aus der App sind automatisch gesperrt.</p>${logout}`, reply.statusCode);
  }

  const ticks = (key: string, title: string, hint: string, on: Place[]) => `<h3 style="margin-top:22px">${title}</h3><p class="muted">${hint}</p><div class="days">${
    PLACES.map((p) => `<label class="box"><input type="checkbox" name="${key}_${p}" value="1"${on.includes(p) ? " checked" : ""}> ${wayText[p]}</label>`).join("")}</div>`;

  route("GET", "", ({ reply }) => overview(reply));

  route("POST", "/drumherum", async ({ reply, form }) => {
    const url = (form.reviewUrl ?? "").trim();
    if (url && !z.url({ protocol: /^https$/ }).max(500).safeParse(url).success) throw new BookingError(400, "Link zur Bewertung: Bitte eine vollständige Adresse mit https:// angeben.");
    const at = (key: string) => PLACES.filter((p) => form[`${key}_${p}`]);
    const note = (key: string, p: Place) => (form[`${key}_${p}`] ?? "").replace(/\r\n/g, "\n").trim().slice(0, 500) || undefined;
    const notes: Notes = Object.fromEntries(PLACES.map((p) => [p, { anfahrt: note("anfahrt", p), vorbereitung: note("vorbereitung", p) }]));
    await db.query("UPDATE booking_settings SET file_places = $1, reminder_places = $2, review_places = $3, review_url = $4, notes = $5",
      [at("datei"), at("erinnerung"), at("bewertung"), url || null, JSON.stringify(notes)]);
    return reply.redirect(BASE, 303);
  }, overview);

  route("POST", "/schalter", async ({ reply, form }) => {
    await db.query("UPDATE booking_settings SET enabled = $1", [form.an === "1"]);
    return reply.redirect(BASE, 303);
  });

  route("POST", "/regeln", async ({ reply, form }) => {
    const f = settingsForm.parse({ mail: "", ...form });
    if (toMinutes(f.eveningTo) <= toMinutes(f.eveningFrom)) throw new BookingError(400, "Abends auf Anfrage: Das Ende muss nach dem Beginn liegen.");
    await db.query("UPDATE booking_settings SET horizon_days = $1, lead_hours = $2, cancel_hours = $3, step_minutes = $4, mail_to = $5, block_unassigned = $6, evening_from = $7, evening_to = $8, evening_days = $9",
      [f.horizon, f.lead, f.cancel, f.step, f.mail || null, !!form.unassigned, f.eveningFrom, f.eveningTo, DAYS.map((_, i) => i + 1).filter((d) => form[`abend_${d}`])]);
    return reply.redirect(BASE, 303);
  }, overview);

  route("POST", "/buchung/:id/absagen", async ({ req, reply, id }) => {
    if (!(await bookingById(db, id))) throw new BookingError(404, "Diese Buchung gibt es nicht mehr.");
    const done = await o.bookings.cancel(id, "firma");
    if (done) {
      await announce(o, req.log, done.booking, done.event, "abgesagt", false);
      if (!(await deliver(o, req.log, cancelledMail(done.booking, "firma")))) {
        return overview(reply, "", `Der Termin ist abgesagt, aber die E-Mail an ${done.booking.name} ging nicht raus. Bitte anrufen: ${done.booking.phone}`);
      }
    }
    return reply.redirect(BASE, 303);
  });

  route("POST", "/anfrage/:id/zusagen", async ({ req, reply, id, form }) => {
    if (!o.publicUrl) throw new BookingError(503, "PUBLIC_URL fehlt auf dem Server, ohne sie gibt es keinen Link zum Absagen.");
    const booked = await o.bookings.accept(id, form.user ?? "");
    if (booked) {
      const link = `${o.publicUrl}/termin/${booked.token}`;
      const mailed = await deliver(o, req.log, confirmationMail(booked.booking, link, noteFacts(await getSettings(db), booked.booking.place)));
      await announce(o, req.log, booked.booking, booked.event, "gebucht");
      if (!mailed) return overview(reply, "", `Der Termin steht, aber die E-Mail an ${booked.booking.name} ging nicht raus. Bitte anrufen: ${booked.booking.phone}`);
    }
    return reply.redirect(BASE, 303);
  }, overview);

  route("POST", "/anfrage/:id/ablehnen", async ({ req, reply, id, form }) => {
    const wish = await o.bookings.decline(id);
    if (wish && !(await deliver(o, req.log, declinedMail(wish, (form.message ?? "").trim().slice(0, 1000))))) {
      return overview(reply, "", `Abgelehnt, aber die E-Mail an ${wish.name} ging nicht raus. Bitte anrufen: ${wish.phone}`);
    }
    return reply.redirect(BASE, 303);
  });

  // ---------- Mitarbeiter ----------

  async function staffPage(reply: FastifyReply, id: string, error = "") {
    const [staff, offers, absences] = await Promise.all([getStaff(db), getOffers(db), getAbsences(db)]);
    const s = staff.find((x) => x.userId === id);
    if (!s) throw new BookingError(404, "Dieser Mitarbeiter ist nicht buchbar.");
    return send(reply, s.displayName, `${back}<h1>${esc(s.displayName)}</h1>${alert(error)}
${bookable(s) ? `<p class="muted">Belegt ist, was im Firmenkalender die Farbe „${esc(s.hiwKategorieName!)}“ hat.</p>`
      : `<p class="warn">Diesem Konto fehlt die Farbe im HIW-Kalender (in der App unter „Mehr“, „Mitarbeiter“). Ohne sie ist nicht zu erkennen, wann ${esc(s.displayName)} belegt ist, deshalb ist niemand buchbar.</p>`}
<form method="post" action="${BASE}/mitarbeiter/${id}"><label for="name">Name für Kunden („Ihr Fachplaner“), am besten Vor- und Nachname</label><input id="name" name="name" maxlength="80" required value="${esc(s.publicName)}">
<h2>Zeitfenster</h2>${DAYS.map((day, i) => `<div class="card"><h3>${day}</h3>${PARTS.map((p) => {
      const w = s.hours[i + 1]?.[p];
      const [from, to] = w ?? usual[p];
      const key = `${i + 1}_${p}`;
      return `<div class="day"><label class="box"><input type="checkbox" name="an_${key}" value="1"${w ? " checked" : ""}> ${partText[p]}</label>
<input type="time" name="von_${key}" value="${from}" aria-label="${day} ${partText[p]} von"><span>bis</span><input type="time" name="bis_${key}" value="${to}" aria-label="${day} ${partText[p]} bis"></div>`;
    }).join("")}</div>`).join("")}
<h2>Wo</h2><p class="muted">Nur so ist ${esc(s.displayName)} buchbar, auch wenn ein Angebot noch andere Wege hat.</p>${PLACES.map((p) => `<label class="box"><input type="checkbox" name="ort_${p}" value="1"${s.places.includes(p) ? " checked" : ""}> ${wayText[p]}</label>`).join("")}
<h2>Angebote</h2>${offers.map((x) => `<label class="box"><input type="checkbox" name="angebot_${x.id}" value="1"${x.staff.includes(id) ? " checked" : ""}> ${esc(x.title)}</label>`).join("")}
<button>Speichern</button></form>
<h2 id="abwesend">Abwesenheiten</h2><p class="muted">In diesen Zeiten ist ${esc(s.displayName)} nicht buchbar. Genehmigter Urlaub aus der App steht hier von selbst.</p>
${absenceList(absences.filter((a) => a.userId === id), id)}
<form method="post" action="${BASE}/mitarbeiter/${id}/abwesend"><div class="two">
<div><label for="from">Erster Tag</label><input id="from" name="from" type="date" required></div>
<div><label for="to">Letzter Tag (leer = nur ein Tag)</label><input id="to" name="to" type="date"></div>
<div><label for="fromTime">Ab Uhrzeit (leer = ganzer Tag)</label><input id="fromTime" name="fromTime" type="time"></div>
<div><label for="toTime">Bis Uhrzeit</label><input id="toTime" name="toTime" type="time"></div></div>
<label for="note">Notiz, nur hier zu sehen (freiwillig)</label><input id="note" name="note" maxlength="120">
<button class="plain">Abwesenheit eintragen</button></form>
<h2>Entfernen</h2><p class="muted">Zeitfenster und Abwesenheiten gehen dabei verloren, gebuchte Termine bleiben.</p>
<form method="post" action="${BASE}/mitarbeiter/${id}/entfernen"><button class="plain">Nicht mehr buchbar</button></form>`, reply.statusCode);
  }

  /** Urlaubstage aus der App kommen einzeln und werden hier wieder zusammengefasst */
  function absenceList(list: Absence[], userId: string) {
    const merged: Absence[] = [];
    for (const a of list) {
      const last = merged.findLast((m) => !m.id);
      if (!a.id && last && addDays(last.to, 1) === a.from && last.fromMinute === a.fromMinute && last.toMinute === a.toMinute) last.to = a.to;
      else merged.push({ ...a });
    }
    if (!merged.length) return `<p class="muted">Nichts eingetragen.</p>`;
    const day = (d: string) => new Intl.DateTimeFormat("de-DE", { timeZone: "UTC", weekday: "short", day: "2-digit", month: "2-digit", year: "numeric" }).format(new Date(`${d}T00:00:00Z`));
    const time = (m: number) => `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
    return `<div class="card">${merged.map((a) => `<div class="away"><span>${day(a.from)}${a.to !== a.from ? ` bis ${day(a.to)}` : ""}${
      a.fromMinute || a.toMinute < 1440 ? `, ${time(a.fromMinute)} bis ${time(a.toMinute)} Uhr` : ""}<br><span class="muted">${a.id ? esc(a.note ?? "") : "Frei laut Urlaub in der App"}</span></span>${
      a.id ? `<form class="inline" method="post" action="${BASE}/mitarbeiter/${userId}/anwesend"><button class="plain" name="absence" value="${a.id}">Löschen</button></form>` : ""}</div>`).join("")}</div>`;
  }

  route("POST", "/mitarbeiter/:id/abwesend", async ({ reply, id, form }) => {
    const f = absenceForm.parse({ note: "", ...form });
    const to = f.to || f.from;
    if (to < f.from) throw new BookingError(400, "Der letzte Tag liegt vor dem ersten.");
    if (!f.fromTime !== !f.toTime) throw new BookingError(400, "Bitte beide Uhrzeiten angeben oder keine.");
    const [a, b] = f.fromTime && f.toTime ? [toMinutes(f.fromTime), toMinutes(f.toTime)] : [0, 1440];
    if (b <= a) throw new BookingError(400, "Die zweite Uhrzeit muss nach der ersten liegen.");
    const r = await db.query(`INSERT INTO booking_absences (user_id, from_date, to_date, from_minute, to_minute, note)
      SELECT user_id, $2, $3, $4, $5, $6 FROM booking_staff WHERE user_id = $1`, [id, f.from, to, a, b, f.note || null]);
    if (!r.rowCount) throw new BookingError(404, "Dieser Mitarbeiter ist nicht buchbar.");
    return reply.redirect(`${BASE}/mitarbeiter/${id}#abwesend`, 303);
  }, staffPage);

  route("POST", "/mitarbeiter/:id/anwesend", async ({ reply, id, form }) => {
    await db.query("DELETE FROM booking_absences WHERE user_id = $1 AND id::text = $2", [id, form.absence ?? ""]);
    return reply.redirect(`${BASE}/mitarbeiter/${id}#abwesend`, 303);
  });

  route("POST", "/mitarbeiter", async ({ reply, form }) => {
    if (!UUID.test(form.user ?? "")) throw new BookingError(400, "Bitte einen Mitarbeiter auswählen.");
    await db.query("INSERT INTO booking_staff (user_id, public_name) SELECT id, display_name FROM users WHERE id = $1 AND active ON CONFLICT DO NOTHING", [form.user]);
    return reply.redirect(`${BASE}/mitarbeiter/${form.user}`, 303);
  }, overview);

  route("GET", "/mitarbeiter/:id", ({ reply, id }) => staffPage(reply, id));

  route("POST", "/mitarbeiter/:id", async ({ reply, id, form }) => {
    const name = text(80, "Bitte einen Namen angeben").parse(form.name ?? "");
    const hours = hoursFrom(form);
    const places = PLACES.filter((p) => form[`ort_${p}`]);
    if (!places.length) throw new BookingError(400, "Bitte mindestens einen Ort ankreuzen.");
    await tx(db, async (c) => {
      const r = await c.query("UPDATE booking_staff SET public_name = $2, hours = $3, places = $4 WHERE user_id = $1", [id, name, JSON.stringify(hours), places]);
      if (!r.rowCount) throw new BookingError(404, "Dieser Mitarbeiter ist nicht buchbar.");
      await c.query("DELETE FROM booking_offer_staff WHERE user_id = $1", [id]);
      await c.query("INSERT INTO booking_offer_staff (offer_id, user_id) SELECT id, $1 FROM booking_offers WHERE id::text = ANY($2)",
        [id, Object.keys(form).filter((k) => k.startsWith("angebot_")).map((k) => k.slice(8))]);
    });
    return reply.redirect(BASE, 303);
  }, staffPage);

  route("POST", "/mitarbeiter/:id/entfernen", async ({ reply, id }) => {
    await db.query("DELETE FROM booking_staff WHERE user_id = $1", [id]);
    return reply.redirect(BASE, 303);
  });

  // ---------- Angebote ----------

  const blank: Offer = { id: "neu", position: 0, group: "", title: "", description: "", minutes: 30, bufferMinutes: 0, places: ["showroom"], parts: [...PARTS], active: true, questions: [], staff: [] };

  async function offerPage(reply: FastifyReply, id: string, error = "") {
    const [offers, staff] = await Promise.all([getOffers(db), getStaff(db)]);
    const x = id === "neu" ? { ...blank, position: (offers.at(-1)?.position ?? 0) + 10 } : offers.find((f) => f.id === id);
    if (!x) throw new BookingError(404, "Dieses Angebot gibt es nicht mehr.");
    const heading = id === "neu" ? "Neues Angebot" : x.title;
    return send(reply, heading, `${back}<h1>${esc(heading)}</h1>${alert(error)}
<form method="post" action="${BASE}/angebot/${x.id}">
<label for="title">Titel</label><input id="title" name="title" maxlength="120" required value="${esc(x.title)}">
<label for="description">Beschreibung</label><textarea id="description" name="description" rows="3" maxlength="600">${esc(x.description)}</textarea>
<div class="two"><div><label for="minutes">Dauer in Minuten</label><input id="minutes" name="minutes" type="number" min="5" max="480" value="${x.minutes}"></div>
<div><label for="buffer">Freier Abstand davor und danach (Minuten)</label><input id="buffer" name="buffer" type="number" min="0" max="240" value="${x.bufferMinutes}"></div>
<div><label for="group">Gruppe auf der Website (leer = ohne Überschrift)</label><input id="group" name="group" maxlength="80" list="groups" value="${esc(x.group)}"><datalist id="groups">${[...new Set(offers.map((f) => f.group).filter(Boolean))].map((g) => `<option value="${esc(g)}">`).join("")}</datalist></div>
<div><label for="position">Reihenfolge, Gruppen stehen nach ihrem ersten Angebot</label><input id="position" name="position" type="number" min="0" max="9999" value="${x.position}"></div></div>
<h2>Wo</h2><p class="muted">Bei mehreren Orten wählt der Kunde.</p>${PLACES.map((p) => `<label class="box"><input type="checkbox" name="ort_${p}" value="1"${x.places.includes(p) ? " checked" : ""}> ${wayText[p]}</label>`).join("")}
<h2>Rückfragen</h2><p class="muted">Je Zeile eine Frage, dahinter mit | getrennt die Antworten zum Anklicken. Ohne Antworten schreibt der Kunde selbst etwas. Kunden dürfen Fragen überspringen.</p><textarea name="questions" rows="4" maxlength="3000" aria-label="Rückfragen" placeholder="Wie groß ist der Raum? | Bis 20 m² | 20 bis 40 m² | Größer">${esc(questionLines(x.questions))}</textarea>
<h2>Buchbar</h2>${PARTS.map((p) => `<label class="box"><input type="checkbox" name="teil_${p}" value="1"${x.parts.includes(p) ? " checked" : ""}> ${partText[p]}</label>`).join("")}
<h2>Mitarbeiter</h2><p class="muted">Ist einer von ihnen frei, wird die Zeit angeboten.</p>${staff.map((s) => `<label class="box"><input type="checkbox" name="ma_${s.userId}" value="1"${x.staff.includes(s.userId) ? " checked" : ""}> ${esc(s.displayName)}${s.places.length < PLACES.length ? ` (nur ${s.places.map((p) => wayText[p]).join(", ")})` : ""}</label>`).join("") || `<p class="muted">Noch niemand buchbar.</p>`}
<label class="box" style="margin-top:20px"><input type="checkbox" name="active" value="1"${x.active ? " checked" : ""}> Auf der Website zeigen</label>
<button>Speichern</button></form>
${id === "neu" ? "" : `<details><summary>Angebot löschen</summary><form method="post" action="${BASE}/angebot/${x.id}/loeschen"><p>Schon gebuchte Termine bleiben bestehen.</p><button class="plain">Löschen</button></form></details>
<h2>Freie Zeiten im Moment</h2>${await preview(x.id)}`}`, reply.statusCode);
  }

  /** So lässt sich vor dem Einschalten prüfen, ob die Belegung stimmt */
  async function preview(id: string) {
    let slots: Slot[];
    try {
      ({ slots } = await o.bookings.slots(id, { preview: true }));
    } catch (e) {
      if (e instanceof BookingError || e instanceof CalendarError) return `<p class="err">${esc(e.message)}</p>`;
      throw e;
    }
    if (!slots.length) return `<p class="muted">Keine freien Zeiten.</p>`;
    const f = (opt: Intl.DateTimeFormatOptions) => new Intl.DateTimeFormat("de-DE", { timeZone: TIME_ZONE, ...opt });
    const day = f({ weekday: "short", day: "2-digit", month: "2-digit" }), time = f({ hour: "2-digit", minute: "2-digit" });
    const byDay = new Map<string, string[]>();
    for (const s of slots) {
      const key = day.format(s.start);
      byDay.set(key, [...(byDay.get(key) ?? []), `${time.format(s.start)} (${s.staff.map((x: Staff) => esc(x.displayName)).join(", ")})`]);
    }
    return `<ul>${[...byDay].map(([d, list]) => `<li><b>${d}</b> ${list.join(", ")}</li>`).join("")}</ul>`;
  }

  route("POST", "/wege", async ({ reply, form }) => {
    const offers = await getOffers(db);
    await tx(db, async (c) => {
      for (const x of offers) {
        const places = PLACES.filter((p) => form[`weg_${x.id}_${p}`]);
        // Ohne Häkchen nur ausblenden, die Wege bleiben fürs Wiedereinschalten stehen
        await c.query("UPDATE booking_offers SET active = $2, places = $3 WHERE id = $1", [x.id, places.length > 0, places.length ? places : x.places]);
      }
    });
    return reply.redirect(BASE, 303);
  });

  route("GET", "/angebot/:id", ({ reply, id }) => offerPage(reply, id));

  route("POST", "/angebot/:id", async ({ reply, id, form }) => {
    const f = offerForm.parse({ description: "", group: "", ...form });
    const parts = PARTS.filter((p) => form[`teil_${p}`]);
    const places = PLACES.filter((p) => form[`ort_${p}`]);
    if (!places.length) throw new BookingError(400, "Bitte mindestens einen Ort ankreuzen.");
    const values = [f.title, f.description, f.minutes, f.buffer, places, f.position, parts, !!form.active, JSON.stringify(questionsFrom(form.questions ?? "")), f.group];
    await tx(db, async (c) => {
      const r = id === "neu"
        ? await c.query(`INSERT INTO booking_offers (title, description, minutes, buffer_minutes, places, position, parts, active, questions, group_title)
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) RETURNING id`, values)
        : await c.query(`UPDATE booking_offers SET title = $1, description = $2, minutes = $3, buffer_minutes = $4, places = $5,
            position = $6, parts = $7, active = $8, questions = $9, group_title = $10 WHERE id = $11 RETURNING id`, [...values, id]);
      const saved = r.rows[0]?.id;
      if (!saved) throw new BookingError(404, "Dieses Angebot gibt es nicht mehr.");
      await c.query("DELETE FROM booking_offer_staff WHERE offer_id = $1", [saved]);
      await c.query("INSERT INTO booking_offer_staff (offer_id, user_id) SELECT $1, user_id FROM booking_staff WHERE user_id::text = ANY($2)",
        [saved, Object.keys(form).filter((k) => k.startsWith("ma_")).map((k) => k.slice(3))]);
    });
    return reply.redirect(BASE, 303);
  }, offerPage);

  route("POST", "/angebot/:id/loeschen", async ({ reply, id }) => {
    await db.query("DELETE FROM booking_offers WHERE id = $1", [id]);
    return reply.redirect(BASE, 303);
  });
}
