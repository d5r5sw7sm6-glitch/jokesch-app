import type { AppUser } from "./auth.js";
import type { BlockedAddress } from "./address-guard.js";
import { userColumns } from "./auth.js";
import { TIME_ZONE, type CalendarEvent } from "./calendar.js";
import { HIW_PREFIX, type EventChange } from "./calendar-watch.js";
import type { Db } from "./db.js";
import { amountText, approvesTimeOff, kindText, mayDecide, openLeaveFor, periodText, type LeaveRow } from "./leave.js";
import { canApprove, dateText, durationText, openFor, type OvertimeRow } from "./overtime.js";
import type { Pusher } from "./push.js";
import { chatQuery } from "./routes/chats.js";

export type NewsKind = "chat" | "termin" | "projekt" | "ueberstunden" | "antraege" | "sicherheit" | "urlaub";

export interface NewsItem {
  id: string;
  kind: NewsKind;
  /** Chat-, Termin-, Projekt- bzw. Eintrags-ID */
  ref: string;
  /** Betrifft genau diesen Benutzer, sonst „Neues für alle“ */
  personal: boolean;
  title: string;
  body: string;
  date: Date | null;
  /** So viel zählt der Eintrag an der Hinweiszahl (ungelesene Nachrichten, offene Anträge) */
  count: number;
}

interface Notice {
  userId: string;
  kind: "termin" | "projekt" | "ueberstunden" | "sicherheit" | "urlaub";
  ref: string;
  personal: boolean;
  title: string;
  body: string;
}
type Alert = Omit<Notice, "userId" | "kind"> & { kind: NewsKind };

/** Mehr Mitteilungen auf einmal (z. B. nach einem großen HIW-Abgleich) werden zu einer zusammengefasst. */
const MAX_ALERTS = 3;
const LEAVE_REF = "urlaub";
const CHANGED = "Termin geändert";
const CREATED = "Neuer Termin";
const REMOVED = "Termin abgesagt";

const short = (s: string, max = 180) => (s.length > max ? `${s.slice(0, max - 1).trimEnd()}…` : s);

/** „[MAX] Montage, Di., 22.12., 09:00 Uhr“ */
export function eventText(e: Pick<CalendarEvent, "title" | "start" | "allDay">) {
  const f = (o: Intl.DateTimeFormatOptions) =>
    new Intl.DateTimeFormat("de-DE", { timeZone: e.allDay ? "UTC" : TIME_ZONE, ...o }).format(new Date(e.start));
  const day = f({ weekday: "short", day: "2-digit", month: "2-digit" });
  return `${e.title}, ${day}${e.allDay ? "" : `, ${f({ hour: "2-digit", minute: "2-digit" })} Uhr`}`;
}

/** Wie „Nur meine“ in der App: die HIW-Farbe des Benutzers, sonst selbst in der App angelegt */
export function isOwnEvent(e: CalendarEvent, u: Pick<AppUser, "id" | "hiwKategorie" | "hiwKategorieName">) {
  if (e.hiwKategorie !== null) return e.hiwKategorie === u.hiwKategorie;
  const name = e.title.match(HIW_PREFIX)?.[1]?.trim();
  if (name) return name.toLowerCase() === u.hiwKategorieName?.toLowerCase();
  return e.createdById === u.id;
}

/**
 * Neuigkeiten je Benutzer, die Hinweiszahl am App-Symbol und die Mitteilungen dazu.
 * Fehler hier dürfen nie verhindern, dass eine Nachricht oder ein Termin gespeichert wird.
 */
export class News {
  private running = new Set<Promise<void>>();

  constructor(private db: Db, private push: Pusher | null = null, private log: (m: string) => void = console.error) {}

  /** Wartet auf alle laufenden Arbeiten im Hintergrund (für die Tests) */
  async idle() {
    while (this.running.size) await Promise.all(this.running);
  }

  private background(work: () => Promise<void>) {
    const p = work().catch((e: Error) => this.log(`Neuigkeiten: ${e.message}`)).finally(() => this.running.delete(p));
    this.running.add(p);
  }

  /** Alles Ungelesene eines Benutzers, neueste zuerst */
  async list(user: AppUser): Promise<{ total: number; items: NewsItem[] }> {
    const [chats, rows, requests, leave] = await Promise.all([
      this.db.query(chatQuery(user, "true"), [user.id]),
      this.db.query(
        `SELECT id, kind, ref, personal, title, body, created_at AS date, 1 AS count
         FROM news WHERE user_id = $1 AND read_at IS NULL`, [user.id]),
      canApprove(user) ? openFor(this.db, user) : [],
      openLeaveFor(this.db, user),
    ]);
    const items: NewsItem[] = [
      ...chats.rows.filter((c) => c.unreadCount > 0).map((c): NewsItem => ({
        id: c.id, kind: "chat", ref: c.id, personal: c.personal, title: c.title,
        body: c.lastMessage ?? "", date: c.lastDate, count: c.unreadCount,
      })),
      ...rows.rows,
    ].sort((a, b) => Number(b.date) - Number(a.date));
    if (requests.length) {
      items.unshift({
        id: "antraege", kind: "antraege", ref: "antraege", personal: true, title: "Anträge warten auf dich",
        body: [...new Set(requests.map((r) => r.userName))].join(", "), date: null, count: requests.length,
      });
    }
    if (leave.length) {
      // Gleiche Art wie oben, damit auch ältere App-Fassungen den Eintrag kennen; „ref“ führt zum Bereich „Urlaub“
      items.unshift({
        id: "urlaubsantraege", kind: "antraege", ref: LEAVE_REF, personal: true, title: "Urlaubsanträge warten auf dich",
        body: [...new Set(leave.map((r) => r.userName))].join(", "), date: null, count: leave.length,
      });
    }
    return { total: items.reduce((n, i) => n + i.count, 0), items };
  }

  /** Neuigkeiten als gelesen markieren. Chats und offene Anträge erledigen sich dort, wo sie hingehören. */
  async markRead(userId: string, ids: string[]) {
    await this.db.query("UPDATE news SET read_at = now() WHERE user_id = $1 AND id = ANY($2::uuid[]) AND read_at IS NULL", [userId, ids]);
    this.refresh([userId]);
  }

  /** Hinweiszahl auf allen Geräten nachziehen, ohne eine Mitteilung zu zeigen */
  refresh(userIds: string[]) {
    if (this.push) this.background(async () => { for (const id of userIds) await this.deliver(id, []); });
  }

  // ---------- Anlässe ----------

  chatMessage(chatId: string, sender: AppUser, preview: string) {
    if (!this.push) return;
    this.background(async () => {
      for (const u of await this.users()) {
        if (u.id === sender.id) continue;
        const c = (await this.db.query(chatQuery(u, "c.id = $2"), [u.id, chatId])).rows[0];
        if (!c) continue;
        await this.deliver(u.id, [{
          kind: "chat", ref: chatId, personal: c.personal, title: c.title, body: `${sender.displayName}: ${preview}`,
        }]);
      }
    });
  }

  /** Termine sehen alle; wer selbst geändert hat (`actorId`), bekommt nichts. */
  calendar(changes: EventChange[], actorId?: string) {
    this.background(async () => {
      const users = await this.users();
      await this.add(changes.flatMap(({ type, event, before }) => users
        .filter((u) => u.id !== (actorId ?? (type === "neu" ? event.createdById : null)))
        .map((u): Notice => ({
          userId: u.id, kind: "termin", ref: event.id,
          // auch wer den Termin gerade verloren hat, ist persönlich betroffen
          personal: isOwnEvent(event, u) || (!!before && isOwnEvent(before, u)),
          title: type === "neu" ? CREATED : type === "geaendert" ? CHANGED : REMOVED,
          body: eventText(event),
        }))));
    });
  }

  /** Neu in einem Projekt: `memberIds` persönlich, bei `everyone` alle anderen als Neues für alle */
  project(p: { id: string; name: string; customerName: string }, memberIds: string[], everyone: boolean, actorId: string) {
    this.background(async () => {
      const users = (await this.users()).filter((u) => u.id !== actorId && (everyone || memberIds.includes(u.id)));
      await this.add(users.map((u): Notice => {
        const personal = memberIds.includes(u.id);
        return { userId: u.id, kind: "projekt", ref: p.id, personal,
          title: personal ? "Du bist jetzt in einem Projekt dabei" : "Neues Projekt für alle", body: `${p.customerName} – ${p.name}` };
      }));
    });
  }

  /** Neuer oder geänderter Antrag: zählt bei allen, die freigeben dürfen, bis er entschieden ist */
  overtimeRequest(e: OvertimeRow) {
    this.background(async () => {
      for (const u of await this.users()) {
        if (!canApprove(u) || u.id === e.userId) continue;
        await this.deliver(u.id, [{
          kind: "antraege", ref: e.id, personal: true, title: e.kind === "freizeit" ? "Freizeit beantragt" : "Überstunden eingetragen",
          body: `${e.userName}: ${durationText(e.minutes)} am ${dateText(e.date)}`,
        }]);
      }
    });
  }

  /** Entschieden oder vom Büro gebucht: der Mitarbeiter erfährt es */
  overtimeDecided(e: OvertimeRow, actorId: string) {
    this.background(async () => {
      if (e.userId !== actorId) {
        const what = e.kind === "freizeit" ? "Freizeit" : "Überstunden";
        await this.add([{
          userId: e.userId, kind: "ueberstunden", ref: e.id, personal: true,
          title: e.createdById !== e.userId ? `${what} gebucht` : `${what} ${e.status}`,
          body: `${durationText(e.minutes)} am ${dateText(e.date)}${e.rejectReason ? `, Grund: ${e.rejectReason}` : ""}`,
        }]);
      }
    });
    this.requestsChanged();
  }

  /** Neuer Antrag oder Wunsch nach Stornierung: an alle, die darüber entscheiden dürfen */
  leaveRequest(r: LeaveRow, actorId: string) {
    this.background(async () => {
      for (const u of await this.users()) {
        if (u.id === actorId || !mayDecide(u, r)) continue;
        await this.deliver(u.id, [{
          kind: "antraege", ref: LEAVE_REF, personal: true, title: r.cancelRequested ? "Stornierung gewünscht" : `${kindText[r.kind]} beantragt`,
          body: `${r.userName}: ${periodText(r)}, ${amountText(r)}`,
        }]);
      }
    });
  }

  /** Entschieden oder von der Buchhaltung eingetragen: der Mitarbeiter erfährt es */
  leaveDecided(r: LeaveRow, title: string, actorId: string) {
    this.background(async () => {
      if (r.userId !== actorId) {
        await this.add([{ userId: r.userId, kind: "urlaub", ref: r.id, personal: true, title,
          body: `${kindText[r.kind]} ${periodText(r)}, ${amountText(r)}${r.rejectReason ? `, Grund: ${r.rejectReason}` : ""}` }]);
      }
    });
    this.requestsChanged();
  }

  /** Hinweis im Herbst auf nicht beantragten Urlaub */
  leaveReminder(list: { userId: string; year: number; text: string }[]) {
    this.background(() => this.add(list.map((r): Notice => (
      { userId: r.userId, kind: "urlaub", ref: `rest-${r.year}`, personal: true, title: "Resturlaub", body: r.text }))));
  }

  /** Ein offener Antrag ist erledigt oder zurückgezogen: Zahl bei den Freigebenden nachziehen */
  requestsChanged() {
    if (!this.push) return;
    this.background(async () => {
      for (const u of await this.users()) if (approvesTimeOff(u)) await this.deliver(u.id, []);
    });
  }

  /** Eine Adresse wurde nach falschen Anmeldungen gesperrt: alle Administratoren erfahren es */
  addressBlocked(b: BlockedAddress) {
    this.background(async () => {
      const admins = (await this.users()).filter((u) => u.role === "admin");
      await this.add(admins.map((u): Notice => ({
        userId: u.id, kind: "sicherheit", ref: b.address, personal: true, title: "Internetadresse gesperrt",
        body: `${b.address} nach 10 falschen Anmeldungen, zuletzt: ${b.reason}. Aufheben unter „Mehr“, „Sicherheit“.`,
      })));
    });
  }

  /** Sperre aufgehoben: Der Hinweis hat sich bei allen erledigt */
  addressReleased(address: string) {
    this.background(async () => {
      const r = await this.db.query(
        "UPDATE news SET read_at = now() WHERE kind = 'sicherheit' AND ref = $1 AND read_at IS NULL RETURNING user_id", [address]);
      this.refresh(r.rows.map((n) => n.user_id));
    });
  }

  // ---------- Speichern und verschicken ----------

  private async users() {
    return (await this.db.query<AppUser>(`SELECT ${userColumns} FROM users WHERE active`)).rows;
  }

  private async add(notices: Notice[]) {
    const byUser = new Map<string, Alert[]>();
    for (const n of notices) {
      // Ein ungelesener „Neuer Termin“ bleibt neu, auch wenn er inzwischen verschoben wurde
      await this.db.query(
        `INSERT INTO news (user_id, kind, ref, personal, title, body) VALUES ($1, $2, $3, $4, $5, $6)
         ON CONFLICT (user_id, kind, ref) WHERE read_at IS NULL DO UPDATE SET
           personal = news.personal OR EXCLUDED.personal, body = EXCLUDED.body, created_at = now(),
           title = CASE WHEN news.title = $7 AND EXCLUDED.title = $8 THEN news.title ELSE EXCLUDED.title END`,
        [n.userId, n.kind, n.ref, n.personal, n.title, n.body, CREATED, CHANGED]);
      byUser.set(n.userId, [...(byUser.get(n.userId) ?? []), n]);
    }
    await this.db.query("DELETE FROM news WHERE created_at < now() - interval '60 days'");
    for (const [userId, list] of byUser) await this.deliver(userId, list);
  }

  /** Mitteilungen mit aktueller Hinweiszahl an alle Geräte; ohne Mitteilung nur die Zahl */
  private async deliver(userId: string, alerts: Alert[]) {
    if (!this.push) return;
    const devices = (await this.db.query<{ token: string; sandbox: boolean }>(
      `SELECT d.token, d.sandbox FROM devices d JOIN sessions s ON s.token_hash = d.session_hash
       WHERE d.user_id = $1 AND s.expires_at > now()`, [userId])).rows;
    if (!devices.length) return;
    const user = (await this.db.query<AppUser>(`SELECT ${userColumns} FROM users WHERE id = $1 AND active`, [userId])).rows[0];
    if (!user) return;
    const badge = (await this.list(user)).total;
    const payloads = !alerts.length ? [{ aps: { badge } }] : this.grouped(alerts).map((a) => ({
      aps: {
        alert: { title: short(a.title, 100), body: short(a.body) },
        badge,
        "thread-id": a.kind === "chat" ? a.ref : a.kind,
        // Nur was einen selbst betrifft, meldet sich mit Ton; Neues für alle kommt leise dazu
        ...(a.personal ? { sound: "default" } : { "interruption-level": "passive" }),
      },
      art: a.kind,
      ref: a.ref,
    }));
    for (const d of devices) {
      for (const payload of payloads) {
        try {
          if (await this.push.send({ ...d, payload })) continue;
          await this.db.query("DELETE FROM devices WHERE token = $1", [d.token]);
        } catch (e) {
          this.log(`Mitteilung nicht verschickt: ${(e as Error).message}`);
        }
        break;
      }
    }
  }

  private grouped(alerts: Alert[]): Alert[] {
    if (alerts.length <= MAX_ALERTS) return alerts;
    const own = alerts.filter((a) => a.personal);
    return [{
      kind: "termin", ref: "", personal: own.length > 0, title: `${alerts.length} Neuigkeiten`,
      body: own.length ? `${own.length} davon ${own.length === 1 ? "betrifft" : "betreffen"} dich.` : "Neues für alle",
    }];
  }
}
