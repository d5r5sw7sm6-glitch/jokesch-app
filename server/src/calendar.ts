import { createSign } from "node:crypto";
import { readFile } from "node:fs/promises";
import { googleColorId, type HiwCategory } from "./hiw.js";

/**
 * Gemeinsamer Firmenkalender in Google Kalender.
 *
 * Der App-Server meldet sich mit einem Google-Dienstkonto an (dieselbe Art Zugang wie der
 * HIW-Kalender-Sync). Der Kalender muss für die Adresse des Dienstkontos mit
 * „Änderungen an Terminen vornehmen“ freigegeben sein. Die Mitarbeiter brauchen kein Google-Konto.
 */

export interface CalendarEvent {
  id: string;
  title: string;
  start: string;
  end: string;
  allDay: boolean;
  location: string | null;
  description: string | null;
  /** Anzeigename aus der App, wenn der Termin in der App angelegt wurde */
  createdBy: string | null;
  /** Benutzer-ID aus der App, wenn der Termin in der App angelegt wurde */
  createdById: string | null;
  /** HIW-Terminnummer, wenn der Termin aus HIW kommt bzw. vom Sync schon zugeordnet ist */
  hiwNr: string | null;
  /** HIW-Unterkategorie (bestimmt die Farbe in HIW), wenn sie in der App gewählt wurde */
  hiwKategorie: number | null;
  /** Google-Terminfarbe (colorId 1–11), z. B. vom Abgleich aus der HIW-Farbe gesetzt */
  colorId: string | null;
  /** Anzeigefarbe „#RRGGBB“ (Farbe aus HIW, sonst Google-Farbe); setzt die Kalender-Route */
  color?: string | null;
  /** Wo der Termin ursprünglich angelegt wurde: „hiw“ (vom HIW-Sync aus HIW übernommen) oder „online“ (App oder Google) */
  origin: "hiw" | "online";
  htmlLink: string | null;
}

export interface EventInput {
  title: string;
  start: string;
  end: string;
  allDay?: boolean;
  location?: string | null;
  description?: string | null;
  /**
   * Farbe in HIW: die Unterkategorie. Der Titel bekommt dann „[Name] “ davor (wie die Termine aus HIW),
   * Google die ähnlichste Terminfarbe. null = keine (Abgleich nimmt seinen Standard). Fehlt = unverändert.
   */
  hiwKategorie?: HiwCategory | null;
}

export interface CalendarProvider {
  list(timeMin: Date, timeMax: Date): Promise<CalendarEvent[]>;
  get(id: string): Promise<CalendarEvent | null>;
  /** `id`: Termin-ID aus `googleEventId`; gibt es sie schon, scheitert es mit `CalendarError` 409 */
  create(input: EventInput, by: { id: string; name: string }, id?: string): Promise<CalendarEvent>;
  update(id: string, input: Partial<EventInput>): Promise<CalendarEvent>;
  remove(id: string): Promise<void>;
}

export class CalendarError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

/** Kennung aus der App als Google-Termin-ID, in derselben Form wie Googles eigene (26 Zeichen aus 0–9 und a–v) */
export const googleEventId = (uuid: string) => BigInt(`0x${uuid.replaceAll("-", "")}`).toString(32).padStart(26, "0");

interface ServiceAccount {
  client_email: string;
  private_key: string;
  token_uri?: string;
}

/** Google-Termin, soweit wir ihn brauchen (Calendar API v3) */
interface GEvent {
  id: string;
  status?: string;
  summary?: string;
  description?: string;
  location?: string;
  htmlLink?: string;
  start?: { dateTime?: string; date?: string; timeZone?: string };
  end?: { dateTime?: string; date?: string; timeZone?: string };
  extendedProperties?: { private?: Record<string, string> };
  colorId?: string;
  creator?: { email?: string };
}

const SCOPE = "https://www.googleapis.com/auth/calendar";
const API = "https://www.googleapis.com/calendar/v3";
export const TIME_ZONE = "Europe/Berlin";

const b64url = (data: string | Buffer) => Buffer.from(data).toString("base64url");

/**
 * serviceEmail: Dienstkonto, über das sowohl der HIW-Sync als auch die App schreiben.
 * Ein Termin stammt aus HIW, wenn ihn das Dienstkonto angelegt hat, er eine HIW-Nummer trägt
 * und nicht aus der App kommt. Alles andere wurde online angelegt (App oder Google-Kalender).
 */
export function toEvent(g: GEvent, serviceEmail?: string): CalendarEvent {
  const allDay = !g.start?.dateTime && !!g.start?.date;
  const priv = g.extendedProperties?.private ?? {};
  const fromHiw = !priv.app_user_id && !!priv.hiw_nr
    && !!serviceEmail && g.creator?.email?.toLowerCase() === serviceEmail.toLowerCase();
  return {
    id: g.id,
    title: g.summary?.trim() || "(ohne Titel)",
    start: g.start?.dateTime ?? g.start?.date ?? "",
    end: g.end?.dateTime ?? g.end?.date ?? "",
    allDay,
    location: g.location || null,
    description: g.description || null,
    createdBy: priv.app_user_name ?? null,
    createdById: priv.app_user_id ?? null,
    hiwNr: priv.hiw_nr ?? null,
    hiwKategorie: /^\d+$/.test(priv.hiw_kategorie ?? "") ? Number(priv.hiw_kategorie) : null,
    colorId: g.colorId ?? null,
    origin: fromHiw ? "hiw" : "online",
    htmlLink: g.htmlLink ?? null,
  };
}

/** „[Name] “ am Titelanfang, wie es der Abgleich für Termine aus HIW schreibt */
const PREFIX = /^\s*\[[^\]]*\]\s*/;

export function stripPrefix(title: string) {
  return title.replace(PREFIX, "");
}

/** Titel mit „[Name] “ der Unterkategorie (ein schon vorhandenes Präfix wird ersetzt) */
export function titleWithCategory(title: string, cat: HiwCategory | null) {
  const bare = stripPrefix(title).trim() || title.trim();
  return cat ? `[${cat.name}] ${bare}` : bare;
}

/** Felder für Google, die aus der Unterkategorie folgen */
function categoryFields(cat: HiwCategory | null) {
  return {
    // leerer Text: der Abgleich wertet das als „keine Farbe gewählt“
    private: { hiw_kategorie: cat ? String(cat.nr) : "" },
    colorId: cat ? googleColorId(cat.color) : undefined,
  };
}

/** Ganztägig: Google erwartet Datum ohne Uhrzeit, das Ende ist exklusiv (Tag danach). */
function times(input: Partial<EventInput>) {
  if (input.start === undefined && input.end === undefined) return {};
  if (input.allDay) {
    const day = (s: string) => s.slice(0, 10);
    return { start: { date: day(input.start!) }, end: { date: day(input.end!) } };
  }
  return {
    start: { dateTime: new Date(input.start!).toISOString(), timeZone: TIME_ZONE },
    end: { dateTime: new Date(input.end!).toISOString(), timeZone: TIME_ZONE },
  };
}

export class GoogleCalendar implements CalendarProvider {
  private token: { value: string; until: number } | null = null;

  constructor(
    private account: ServiceAccount,
    private calendarId: string,
    private fetchFn: typeof fetch = fetch,
  ) {}

  static async fromFile(file: string, calendarId: string) {
    let account: ServiceAccount;
    try {
      account = JSON.parse(await readFile(file, "utf8"));
    } catch {
      throw new Error(`Google-Dienstkonto-Datei ${file} ist nicht lesbar oder kein JSON.`);
    }
    if (!account.client_email || !account.private_key) {
      throw new Error(`In ${file} fehlen client_email oder private_key.`);
    }
    return new GoogleCalendar(account, calendarId);
  }

  get serviceAccountEmail() {
    return this.account.client_email;
  }

  /** Zugriffstoken per signiertem JWT holen (gilt 1 Stunde, wird 5 Minuten vorher erneuert). */
  private async accessToken(): Promise<string> {
    if (this.token && this.token.until > Date.now()) return this.token.value;
    const tokenUri = this.account.token_uri ?? "https://oauth2.googleapis.com/token";
    const now = Math.floor(Date.now() / 1000);
    const header = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
    const claims = b64url(
      JSON.stringify({ iss: this.account.client_email, scope: SCOPE, aud: tokenUri, iat: now, exp: now + 3600 }),
    );
    const signature = createSign("RSA-SHA256").update(`${header}.${claims}`).sign(this.account.private_key);
    const res = await this.fetchFn(tokenUri, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
        assertion: `${header}.${claims}.${b64url(signature)}`,
      }),
    });
    if (!res.ok) throw new CalendarError(502, "Anmeldung bei Google fehlgeschlagen. Ist das Dienstkonto noch gültig?");
    const body = (await res.json()) as { access_token: string; expires_in?: number };
    this.token = { value: body.access_token, until: Date.now() + ((body.expires_in ?? 3600) - 300) * 1000 };
    return body.access_token;
  }

  private async call<T>(method: string, path: string, opts: { query?: Record<string, string>; body?: unknown } = {}) {
    const url = new URL(`${API}/calendars/${encodeURIComponent(this.calendarId)}${path}`);
    for (const [k, v] of Object.entries(opts.query ?? {})) url.searchParams.set(k, v);
    const res = await this.fetchFn(url, {
      method,
      headers: {
        authorization: `Bearer ${await this.accessToken()}`,
        ...(opts.body ? { "content-type": "application/json" } : {}),
      },
      body: opts.body ? JSON.stringify(opts.body) : undefined,
    });
    if (res.status === 404 || res.status === 410) throw new CalendarError(404, "Termin nicht gefunden");
    if (res.status === 409) throw new CalendarError(409, "Diesen Termin gibt es schon.");
    if (res.status === 403) {
      throw new CalendarError(502, "Google verweigert den Zugriff. Ist der Kalender für das Dienstkonto freigegeben?");
    }
    if (!res.ok) throw new CalendarError(502, `Google Kalender antwortet mit Fehler ${res.status}`);
    return (res.status === 204 ? undefined : await res.json()) as T;
  }

  async list(timeMin: Date, timeMax: Date) {
    const events: CalendarEvent[] = [];
    let pageToken: string | undefined;
    do {
      const page = await this.call<{ items?: GEvent[]; nextPageToken?: string }>("GET", "/events", {
        query: {
          timeMin: timeMin.toISOString(),
          timeMax: timeMax.toISOString(),
          singleEvents: "true",
          orderBy: "startTime",
          maxResults: "2500",
          timeZone: TIME_ZONE,
          ...(pageToken ? { pageToken } : {}),
        },
      });
      for (const g of page.items ?? []) if (g.status !== "cancelled") events.push(toEvent(g, this.serviceAccountEmail));
      pageToken = page.nextPageToken;
    } while (pageToken);
    return events;
  }

  async get(id: string) {
    try {
      const g = await this.call<GEvent>("GET", `/events/${encodeURIComponent(id)}`);
      return g.status === "cancelled" ? null : toEvent(g, this.serviceAccountEmail);
    } catch (e) {
      if (e instanceof CalendarError && e.status === 404) return null;
      throw e;
    }
  }

  async create(input: EventInput, by: { id: string; name: string }, id?: string) {
    const cat = input.hiwKategorie ?? null;
    const extra = categoryFields(cat);
    const g = await this.call<GEvent>("POST", "/events", {
      body: {
        ...(id ? { id } : {}),
        summary: input.hiwKategorie === undefined ? input.title : titleWithCategory(input.title, cat),
        location: input.location || undefined,
        description: input.description || undefined,
        ...times(input),
        ...(extra.colorId ? { colorId: extra.colorId } : {}),
        // Keine hiw_nr setzen: die vergibt der HIW-Sync, wenn er den Termin übernimmt.
        extendedProperties: {
          private: { app_user_id: by.id, app_user_name: by.name, ...(cat ? extra.private : {}) },
        },
      },
    });
    return toEvent(g, this.serviceAccountEmail);
  }

  async update(id: string, input: Partial<EventInput>) {
    const body: Record<string, unknown> = { ...times(input) };
    if (input.title !== undefined) body.summary = input.title;
    if (input.location !== undefined) body.location = input.location ?? "";
    if (input.description !== undefined) body.description = input.description ?? "";
    if (input.hiwKategorie !== undefined) {
      // Titel muss dann mitkommen (die Route ergänzt ihn), damit das Präfix stimmt
      if (input.title !== undefined) body.summary = titleWithCategory(input.title, input.hiwKategorie);
      const extra = categoryFields(input.hiwKategorie);
      // PATCH ergänzt einzelne Schlüssel in extendedProperties.private, hiw_nr usw. bleiben erhalten
      body.extendedProperties = { private: extra.private };
      // ohne Farbe: Google-Standardfarbe des Kalenders
      body.colorId = extra.colorId ?? null;
    }
    // PATCH lässt extendedProperties (z. B. hiw_nr vom Sync) sonst unverändert
    return toEvent(await this.call<GEvent>("PATCH", `/events/${encodeURIComponent(id)}`, { body }), this.serviceAccountEmail);
  }

  async remove(id: string) {
    await this.call<void>("DELETE", `/events/${encodeURIComponent(id)}`);
  }
}
