import type { FastifyBaseLogger, FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import {
  type Booking, bookable, bookingByToken, Bookings, BookingError, cancellable, customerFacts, getOffers, getSettings, getStaff, noteFacts, PLACES, placeText, type Slot, whenText, whereText,
} from "../booking.js";
import { BRAND, FONTS, LOGO } from "../brand.js";
import { cancelledMail, confirmationMail, requestedMail, staffMail, wishMail } from "../booking-mail.js";
import { CalendarError, type CalendarEvent } from "../calendar.js";
import { forgetEvent, rememberEvent } from "../calendar-watch.js";
import { COMPANY, OFFICE_EMAIL } from "../company.js";
import type { Db } from "../db.js";
import { esc } from "../html.js";
import type { Mail, Mailer } from "../mail.js";
import type { News } from "../news.js";
import type { Storage } from "../storage.js";
import { berlinDay } from "../overtime.js";
import { dailyLimit, hourlyLimit } from "../throttle.js";
import { html as page } from "./web-pages.js";
import { type Attachments, FileError, filesInput, fitting, readFiles, REQUEST_BODY_LIMIT, requestFolder, saveFiles } from "./website.js";

/** Seiten für Kunden sehen aus wie die Website: immer dunkel, mit Logo und Poppins */
const CSS = `
@font-face{font-family:Poppins;src:url(/termin/poppins.woff2) format("woff2");font-weight:300 500}
@font-face{font-family:Poppins;src:url(/termin/poppins-fett.woff2) format("woff2");font-weight:600 900}
:root{color-scheme:dark;--bg:${BRAND.black};--card:${BRAND.card};--ink:${BRAND.text};--mute:${BRAND.muted};--line:${BRAND.line};--link:${BRAND.blue}}
main{padding-top:40px}img{display:block;margin-bottom:44px}h1{font-size:clamp(34px,9vw,46px);font-weight:900;letter-spacing:-.06em;line-height:.98;margin-bottom:26px}h1 i{font-style:normal;color:${BRAND.blue}}
dl div{display:block;padding:14px 0}dt{font-size:14px}dd{text-align:left;font-weight:600}button{background:${BRAND.blue}}`;
const html = (reply: FastifyReply, code: number, title: string, body: string) => page(reply, code, title,
  `<img src="/termin/logo.png" width="${LOGO.width}" height="${LOGO.height}" alt="media@home Jokesch">${body.replace(/<\/h1>/, "<i>.</i></h1>")}`, CSS);

const line = (max: number) => z.string().trim().max(max).transform((s) => s.replace(/[\u0000-\u001f]+/g, " "));
/** Ein Name mit Internetadresse ist Werbung */
const name = line(80).pipe(z.string().min(2, "Bitte geben Sie Ihren Namen an.").refine((s) => !/:\/\/|www\.|\S\.\S+\//i.test(s), "Bitte geben Sie nur Ihren Namen an."));
const input = z.object({
  angebot: z.uuid("Bitte wählen Sie ein Angebot."),
  beginn: z.iso.datetime("Bitte wählen Sie eine Uhrzeit."),
  /** Fehlt er, gilt der erste Ort des Angebots */
  ort: z.enum(PLACES).optional(),
  name,
  email: line(200).pipe(z.email("Bitte prüfen Sie Ihre E-Mail-Adresse.")),
  telefon: line(40).pipe(z.string().regex(/^[+0-9][0-9 ()/.-]{4,}$/, "Bitte geben Sie eine Telefonnummer an.")),
  adresse: line(200).default(""),
  nachricht: z.string().trim().max(2000, "Die Nachricht ist zu lang (höchstens 2000 Zeichen).").default(""),
  /** Abends: nur anfragen, der Termin steht erst nach unserer Zusage */
  anfrage: z.boolean().default(false),
  /** Für Menschen unsichtbar; ausgefüllt = Spam */
  webseite: z.string().max(500).default(""),
  antworten: z.array(z.object({ frage: line(200), antwort: z.string().trim().max(500, "Eine Antwort ist zu lang (höchstens 500 Zeichen).") })).max(20).default([]),
  /** Fotos und Pläne */
  dateien: filesInput,
  /** Darf nach dem Termin einmal um eine Bewertung gebeten werden */
  bewertung: z.boolean().default(false),
});

export interface BookingContext {
  db: Db;
  bookings: Bookings;
  mailer: Mailer | null;
  storage: Storage;
  news: News;
  publicUrl?: string;
}

/** Meldet Buchung oder Absage an Mitarbeiter, Büro und in der App. Der Termin steht schon fest, Fehler hier ändern nichts mehr. */
export async function announce(o: BookingContext, log: FastifyBaseLogger, b: Booking, event: CalendarEvent | null, what: "gebucht" | "abgesagt", mails = true, files: Attachments = []) {
  try {
    if (event) {
      if (what === "gebucht") await rememberEvent(o.db, event);
      else await forgetEvent(o.db, event.id);
      // Kein Benutzer der App: Alle erfahren davon, auch der gebuchte Mitarbeiter
      o.news.calendar([{ type: what === "gebucht" ? "neu" : "abgesagt", event }], "website");
    }
    if (!mails) return;
    const { mailTo } = await getSettings(o.db);
    for (const to of new Set([b.staffEmail, mailTo].filter((x): x is string => !!x).map((x) => x.toLowerCase()))) {
      await deliver(o, log, staffMail(b, to, what, files));
    }
  } catch (e) {
    log.error(`Termin ${what}, aber nicht gemeldet: ${(e as Error).message}`);
  }
}

/** false = nicht verschickt */
export async function deliver(o: BookingContext, log: FastifyBaseLogger, mail: Mail): Promise<boolean> {
  try {
    if (!o.mailer) throw new Error("kein Postfach eingerichtet");
    await o.mailer.send(mail);
    return true;
  } catch (e) {
    log.error(`E-Mail zur Terminbuchung nicht verschickt: ${(e as Error).message}`);
    return false;
  }
}

/** Buchung auf der Website: öffentlich, deshalb eng begrenzt und nur für unsere eigenen Seiten. */
export function bookingApi(app: FastifyInstance, o: BookingContext & { origins: string[] }) {
  // Was im Kalender klemmt, steht im Protokoll; Besucher erfahren nur, dass es gerade nicht geht
  app.setErrorHandler((err, req, reply) => {
    if (err instanceof FileError) return reply.code(err.status).send({ error: err.message });
    if (!(err instanceof CalendarError)) throw err;
    req.log.error(err);
    return reply.code(503).send({ error: "Die Online-Buchung ist gerade nicht möglich. Bitte rufen Sie uns an." });
  });
  const mayLook = hourlyLimit(200, 5000);
  const mayBook = hourlyLimit(8, 60);
  const perDay = dailyLimit(5);

  function allowOrigin(req: FastifyRequest, reply: FastifyReply): boolean {
    reply.header("vary", "Origin").header("cache-control", "no-store");
    const { origin } = req.headers;
    if (!origin || !o.origins.includes(origin)) return false;
    reply.header("access-control-allow-origin", origin);
    return true;
  }
  const guard = (limit: (ip: string) => boolean) => async (req: FastifyRequest, reply: FastifyReply) => {
    if (!allowOrigin(req, reply)) return reply.code(403).send({ error: "Nicht erlaubt" });
    if (!limit(req.ip)) return reply.code(429).send({ error: "Zu viele Anfragen. Bitte versuchen Sie es später noch einmal oder rufen Sie uns an." });
  };

  app.options("/website/termine", async (req, reply) => {
    if (!allowOrigin(req, reply)) return reply.code(403).send();
    return reply.header("access-control-allow-methods", "POST").header("access-control-allow-headers", "content-type")
      .header("access-control-max-age", "86400").code(204).send();
  });

  /** Angebote, die sich gerade buchen lassen; leer = die Website zeigt ihr Anfrageformular */
  app.get("/website/termine", { onRequest: guard(mayLook) }, async () => {
    const [settings, offers, staff] = await Promise.all([getSettings(o.db), getOffers(o.db), getStaff(o.db)]);
    const ready = staff.filter((s) => bookable(s) && Object.keys(s.hours).length);
    // Nur Orte, an denen auch jemand Termine übernimmt
    const open = offers.filter((x) => x.active)
      .map((x) => ({ ...x, places: x.places.filter((p) => ready.some((s) => x.staff.includes(s.userId) && s.places.includes(p))) }))
      .filter((x) => x.places.length);
    // Jede Gruppe am Stück, auch wenn die Reihenfolge der Angebote sie mischt
    const groups = [...new Set(open.map((x) => x.group))];
    open.sort((a, b) => groups.indexOf(a.group) - groups.indexOf(b.group));
    return {
      tage: settings.horizonDays,
      dateien: settings.filePlaces,
      bewertung: settings.reviewUrl ? settings.reviewPlaces : [],
      angebote: !settings.enabled ? [] : open.map((x) => ({
        id: x.id, titel: x.title, text: x.description, minuten: x.minutes, orte: x.places, fragen: x.questions, gruppe: x.group,
      })),
    };
  });

  app.get("/website/termine/frei", { onRequest: guard(mayLook) }, async (req) => {
    const { angebot, ort: place } = z.object({ angebot: z.uuid("Bitte wählen Sie ein Angebot."), ort: z.enum(PLACES).optional() }).parse(req.query);
    const [{ slots }, { slots: evening }] = await Promise.all([o.bookings.slots(angebot, { place }), o.bookings.slots(angebot, { evening: true, place })]);
    const list = (s: Slot[]) => s.map((x) => ({ tag: berlinDay(x.start), beginn: x.start.toISOString(), ende: x.end.toISOString(), teil: x.part }));
    // Nur Zeiten: Wer wann frei oder verplant ist, geht die Website nichts an
    return { zeiten: list(slots), anfragen: list(evening) };
  });

  app.post("/website/termine", { bodyLimit: REQUEST_BODY_LIMIT, onRequest: guard(mayBook) }, async (req, reply) => {
    const d = input.parse(req.body);
    if (d.webseite) return reply.code(201).send({ ok: true });
    // Ohne Adresse des Servers gäbe es keinen Link zum Absagen
    if (!o.publicUrl) throw new BookingError(503, "Die Online-Buchung ist gerade nicht möglich. Bitte rufen Sie uns an.");
    const place = d.ort ?? (await getOffers(o.db)).find((x) => x.id === d.angebot)?.places[0] ?? "showroom";
    const settings = await getSettings(o.db);
    if (d.dateien.length && !settings.filePlaces.includes(place)) throw new BookingError(400, "Dateien lassen sich hier leider nicht mitschicken.");
    const files = readFiles(d.dateien);
    const filesFolder = files.length ? requestFolder(`Termin ${d.name}`) : null;
    const customer = {
      place, name: d.name, email: d.email, phone: d.telefon, address: d.adresse || null, message: d.nachricht || null, answers: d.antworten, filesFolder,
      reviewOk: d.bewertung && !!settings.reviewUrl && settings.reviewPlaces.includes(place),
    };
    // Erst nach der Buchung ablegen, sonst blieben bei einer vergebenen Zeit Dateien liegen. In der E-Mail an uns hängen sie ohnehin.
    const keepFiles = async () => {
      if (!filesFolder) return;
      await saveFiles(o.storage, filesFolder, files).catch(async (e) => {
        req.log.error(`Dateien zum Termin nicht abgelegt: ${(e as Error).message}`);
        await o.bookings.forgetFiles(filesFolder);
      });
    };
    const counted = perDay(req.ip);
    if (!counted) throw new BookingError(429, "Von Ihrem Anschluss kamen heute schon mehrere Buchungen. Bitte rufen Sie uns an.");
    const notCounted = (e: unknown) => { counted.undo(); throw e; };
    if (d.anfrage) {
      const { wish, staff } = await o.bookings.request(d.angebot, new Date(d.beginn), customer).catch(notCounted);
      await keepFiles();
      const mailed = await deliver(o, req.log, requestedMail(wish));
      void (async () => {
        const { mailTo } = settings;
        const to = new Set([...staff.map((s) => s.email), mailTo].filter((x): x is string => !!x).map((x) => x.toLowerCase()));
        // Ohne hinterlegte Adresse ginge die Anfrage unter
        for (const x of to.size ? to : [OFFICE_EMAIL]) await deliver(o, req.log, wishMail(wish, x, `${o.publicUrl}/terminbuchung`, fitting(files)));
      })().catch((e) => req.log.error(`Anfrage nicht gemeldet: ${(e as Error).message}`));
      return reply.code(201).send({ ok: true, anfrage: true, titel: wish.offerTitle, wann: whenText(wish), ort: placeText[wish.place], wo: whereText(wish), mail: mailed });
    }
    const { booking, token, event } = await o.bookings.book(d.angebot, new Date(d.beginn), customer).catch(notCounted);
    await keepFiles();
    const link = `${o.publicUrl}/termin/${token}`;
    const mailed = await deliver(o, req.log, confirmationMail(booking, link, noteFacts(settings, booking.place)));
    void announce(o, req.log, booking, event, "gebucht", true, fitting(files));
    return reply.code(201).send({
      ok: true, titel: booking.offerTitle, wann: whenText(booking), ort: placeText[booking.place], wo: whereText(booking), fachplaner: booking.staffName,
      // Kam die E-Mail nicht an, zeigt die Website den Link zum Absagen selbst
      mail: mailed, ...(mailed ? {} : { absagen: link }),
    });
  });
}

const TOKEN = /^[A-Za-z0-9_-]{43}$/;

/** /termin/<token>: Termin ansehen und absagen. Erst der Knopf sagt ab, denn Virenscanner rufen Links in E-Mails selbst auf. */
export function bookingPages(app: FastifyInstance, o: BookingContext) {
  const contact = `<p class="muted">Fragen? Rufen Sie uns an: <a href="tel:${COMPANY.phone.replace(/\s/g, "")}">${COMPANY.phone}</a></p>`;
  const find = async (token: string) => (TOKEN.test(token) ? bookingByToken(o.db, token) : undefined);
  const missing = (reply: FastifyReply) => html(reply, 404, "Termin nicht gefunden",
    `<h1>Termin nicht gefunden</h1><p>Der Link ist nicht vollständig, oder der Termin liegt schon länger zurück.</p>${contact}`);

  async function show(reply: FastifyReply, token: string, saved: Booking, error = "", code = 200) {
    const b = await o.bookings.current(saved);
    const settings = await getSettings(o.db);
    const { cancelHours } = settings;
    const past = b.endsAt.getTime() <= Date.now();
    const action = b.cancelledAt ? `<p role="status"><b>Dieser Termin ist abgesagt.</b></p>`
      : past ? `<p>Dieser Termin liegt in der Vergangenheit.</p>`
        : cancellable(b, cancelHours) ? `<form method="post" action="/termin/${token}/absagen"><button type="submit">Termin jetzt absagen</button></form>
<p class="muted" style="margin-top:12px">Möchten Sie den Termin behalten, müssen Sie hier nichts tun.</p>`
          : `<p>So kurz vorher geht die Absage nur noch telefonisch.</p>`;
    return html(reply, code, "Ihr Termin bei Jokesch", `<h1>Ihr Termin bei Jokesch</h1>${error ? `<p class="err" role="alert">${esc(error)}</p>` : ""}
<div class="card"><dl>${[...customerFacts(b), ...(b.cancelledAt || past ? [] : noteFacts(settings, b.place))].map(([k, v]) => `<div><dt>${esc(k)}</dt><dd>${esc(v).replace(/\n/g, "<br>")}</dd></div>`).join("")}</dl></div>${action}${contact}`);
  }

  const file = (path: string, type: string, content: Buffer) =>
    app.get(path, async (_req, reply) => reply.type(type).header("cache-control", "public, max-age=604800").send(content));
  file("/termin/logo.png", "image/png", LOGO.png);
  file("/termin/poppins.woff2", "font/woff2", FONTS.regular);
  file("/termin/poppins-fett.woff2", "font/woff2", FONTS.bold);

  app.get<{ Params: { token: string } }>("/termin/:token", async (req, reply) => {
    const b = await find(req.params.token);
    return b ? show(reply, req.params.token, b) : missing(reply);
  });

  app.post<{ Params: { token: string } }>("/termin/:token/absagen", async (req, reply) => {
    const { token } = req.params;
    const b = await find(token);
    if (!b) return missing(reply);
    try {
      const done = await o.bookings.cancel(b.id, "kunde");
      if (done) {
        void announce(o, req.log, done.booking, done.event, "abgesagt");
        await deliver(o, req.log, cancelledMail(done.booking, "kunde"));
      }
    } catch (e) {
      req.log.error(e);
      const known = e instanceof BookingError;
      return show(reply, token, b, known ? e.message : "Das hat gerade nicht geklappt. Bitte versuchen Sie es gleich noch einmal oder rufen Sie uns an.", known ? e.status : 502);
    }
    return reply.redirect(`/termin/${token}`, 303);
  });
}
