import { X509Certificate } from "node:crypto";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { Connection, Request, TYPES } from "tedious";

/** Ein Kunde aus der HIW-Warenwirtschaft (nur Anzeige: Name, Anschrift, Telefon, E-Mail). */
export interface HiwCustomer {
  kundnr: number;
  name: string;
  firma: string | null;
  strasse: string | null;
  plz: string | null;
  ort: string | null;
  telefon: string | null;
  mobil: string | null;
  email: string | null;
}

/** Kundenstufe nach dem Umsatz der letzten 10 Jahre; null = keine Stufe. Beträge bekommt die App nie. */
export type HiwTier = "gold" | "silber" | "bronze";

/** Eine Unterkategorie aus dem HIW-Kalender; daran hängt in HIW die Farbe eines Termins. */
export interface HiwCategory {
  nr: number;
  name: string;
  /** „#RRGGBB“ oder null, wenn in HIW keine Farbe hinterlegt ist */
  color: string | null;
}

/** Ein Kunde mit allen Kontaktfeldern für die Kundenseite der App */
export interface HiwCustomerDetail {
  kundnr: number;
  name: string | null;
  vorname: string | null;
  firma: string | null;
  /** Straßenname ohne Hausnummer (bei alten Kunden steht die Nummer manchmal mit darin) */
  strasse: string | null;
  hausnummer: string | null;
  plz: string | null;
  ort: string | null;
  telefon1: string | null;
  telefon2: string | null;
  mobil: string | null;
  email: string | null;
}

/** Eine Position aus der Kartei eines Kunden (Rechnungen und Lieferscheine) */
export interface HiwKarteiItem {
  /** „JJJJ-MM-TT“ */
  datum: string | null;
  fabrikat: string | null;
  /** „Bezeichnung Verkauf“, ohne das Fabrikat vorne */
  bezeichnung: string;
  /** Rückgaben sind negativ, Arbeitszeit auch mit Komma */
  menge: number | null;
  /** R = Rechnung, L = Lieferschein */
  art: string;
}

export interface HiwKarteiPage {
  items: HiwKarteiItem[];
  /** true, wenn es noch ältere Positionen gibt (nachladen mit offset) */
  more: boolean;
}

/** Einheit auf dem Lieferschein */
export type HiwUnit = "Stk" | "m";

/** Eine offene Position eines Auftrags, Felder wie in der Kartei */
export interface HiwOrderItem {
  /** Position im Auftrag (`VERKAUF.NR`), damit ein Lieferschein der App sie wiederfindet */
  pos: number;
  fabrikat: string | null;
  bezeichnung: string;
  /** noch offene Menge */
  menge: number | null;
  /** ursprünglich bestellte Menge */
  bestellt: number | null;
  einheit: HiwUnit;
}

/** Ein offener Auftrag mit seinen noch offenen Positionen */
export interface HiwOrder {
  auftragsnr: number;
  /** zweite Belegnummer in HIW, z. B. „V-123456“ */
  belegnr: string | null;
  /** „JJJJ-MM-TT“ */
  datum: string | null;
  kunde: HiwCustomer;
  positionen: HiwOrderItem[];
}

export interface HiwArticle {
  /** mit Fabrikat, z. B. „Sonos Era 100“ */
  name: string;
  unit: HiwUnit;
}

export interface HiwCustomerProvider {
  search(query: string): Promise<HiwCustomer[]>;
  /** Wählbare Unterkategorien (Farben) des HIW-Kalenders */
  categories?(): Promise<HiwCategory[]>;
  /** Ein Kunde mit allen Kontaktfeldern; null, wenn es die Nummer nicht gibt */
  customer?(kundnr: number): Promise<HiwCustomerDetail | null>;
  /** Kartei des Kunden, neueste zuerst, KARTEI_PAGE Positionen ab offset */
  kartei?(kundnr: number, offset: number): Promise<HiwKarteiPage>;
  /** Offene Aufträge, neueste zuerst; mit Kundennummer nur die dieses Kunden */
  openOrders?(kundnr?: number): Promise<HiwOrder[]>;
  /** Bezeichnungen der meistverkauften Artikel */
  articles?(): Promise<HiwArticle[]>;
  /** Alle Kunden mit Stufe (wenige hundert) */
  tiers?(): Promise<Map<number, HiwTier>>;
}

export class HiwError extends Error {
  /** userMessage: Text für die App; ohne ihn sieht sie nur „HIW ist gerade nicht erreichbar …“ */
  constructor(public status: number, message: string, public userMessage?: string) {
    super(message);
  }
}

/** Platzhalter für LIKE unschädlich machen: % _ [ werden wörtlich gesucht */
export function likeEscape(s: string) {
  return s.replace(/[[%_]/g, (c) => `[${c}]`);
}

/** Suchbegriff in Wörter zerlegen (Leerzeichen, Komma oder Semikolon; höchstens 4, je höchstens 40 Zeichen) */
export function searchWords(query: string) {
  // ganze Telefonnummer mit Leerzeichen/Strichen („0211 / 123-45“, „+49 211 …“) als eine Nummer
  if (/^[\d\s/+\-()]+$/.test(query.trim())) {
    const digits = query.replace(/\D/g, "").replace(/^49(?=\d{6})/, "0").replace(/^0049/, "0");
    if (digits.length >= 5 && /[\s/\-()+]/.test(query.trim())) return [digits.slice(0, 40)];
  }
  return query.trim().split(/[\s,;]+/).filter(Boolean).slice(0, 4).map((w) => w.slice(0, 40));
}

/**
 * Höchstzahl Treffer je Suche (in HIW gibt es z. B. über 230 Einträge mit „Müller“).
 * Geliefert wird einer mehr, damit die App erkennt, dass es noch weitere gibt.
 */
export const MAX_RESULTS = 300;

/**
 * SQL für die Suche: jedes Wort muss in Name, Vorname, Firma, Straße, Ort oder PLZ vorkommen,
 * Zahlen ab 5 Ziffern auch in einer Telefonnummer.
 * Eine reine Zahl findet zusätzlich die Kundennummer.
 * Sortierung nach Treffergüte des ersten Worts: Kundennummer, Nachname genau („Müller“),
 * Nachname beginnt damit („Müller-Lang“), Vorname/Firma beginnt damit, Wortanfang
 * irgendwo („Familie Müller“), sonst irgendwo enthalten („Baumüller“); danach alphabetisch.
 */
export function searchSql(words: string[]) {
  // Telefonnummern stehen in HIW uneinheitlich (Leerzeichen, „/“, „-“, „+49“): vor dem Vergleich angleichen
  const phone = (col: string) =>
    `REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(${col},' ',''),'/',''),'-',''),'(',''),')',''),'+49','0'),'0049','0')`;
  const conds = words.map((w, i) => {
    const tel = /^\d{5,}$/.test(w)
      ? ` OR ${phone("TELEFON1")} LIKE @w${i} OR ${phone("TELEFON2")} LIKE @w${i} OR ${phone("MOBILTEL")} LIKE @w${i}`
      : "";
    return `(NAME LIKE @w${i} OR VORNAME LIKE @w${i} OR FIRMA LIKE @w${i} OR ort LIKE @w${i} OR PLZ LIKE @w${i} OR strasse LIKE @w${i}${tel})`;
  });
  const byNumber = words.length === 1 && /^\d{1,9}$/.test(words[0]!) ? " OR KUNDNR = @nr" : "";
  const nrRank = byNumber ? "WHEN KUNDNR = @nr THEN 0 " : "";
  const rank = `CASE ${nrRank}WHEN NAME = @x0 THEN 1 WHEN NAME LIKE @p0 THEN 2
    WHEN VORNAME LIKE @p0 OR FIRMA LIKE @p0 THEN 3
    WHEN NAME LIKE @s0 OR FIRMA LIKE @s0 THEN 4 ELSE 5 END`;
  return `SET LOCK_TIMEOUT 3000;
SELECT TOP ${MAX_RESULTS + 1} KUNDNR, RTRIM(NAME) AS NAME, RTRIM(VORNAME) AS VORNAME, RTRIM(FIRMA) AS FIRMA,
  RTRIM(strasse) AS STRASSE, RTRIM(PLZ) AS PLZ, RTRIM(ort) AS ORT,
  RTRIM(TELEFON1) AS TELEFON1, RTRIM(TELEFON2) AS TELEFON2, RTRIM(MOBILTEL) AS MOBILTEL, RTRIM(EMAIL) AS EMAIL
FROM dbo.KUNDSTAMM WITH (READCOMMITTED)
WHERE (${conds.join(" AND ")})${byNumber}
ORDER BY ${rank}, NAME, VORNAME, ort, strasse;`;
}

const clean = (v: unknown) => {
  const s = typeof v === "string" ? v.trim() : "";
  return s === "" ? null : s;
};

export function toCustomer(row: Record<string, unknown>): HiwCustomer {
  const person = [clean(row.VORNAME), clean(row.NAME)].filter(Boolean).join(" ");
  const firma = clean(row.FIRMA);
  return {
    kundnr: Number(row.KUNDNR),
    name: person || firma || `Kunde ${row.KUNDNR}`,
    firma: firma && firma !== person ? firma : null,
    strasse: clean(row.STRASSE),
    plz: clean(row.PLZ),
    ort: clean(row.ORT),
    telefon: clean(row.TELEFON1) ?? clean(row.TELEFON2),
    mobil: clean(row.MOBILTEL),
    email: clean(row.EMAIL),
  };
}

/** Ein Kunde mit allen Kontaktfeldern. Das Lesekonto darf nur die genannten Spalten lesen. */
export const CUSTOMER_SQL = `SET LOCK_TIMEOUT 3000;
SELECT KUNDNR, RTRIM(NAME) AS NAME, RTRIM(VORNAME) AS VORNAME, RTRIM(FIRMA) AS FIRMA,
  RTRIM(strassenname) AS STRASSENNAME, RTRIM(hausnummer) AS HAUSNUMMER, RTRIM(strasse) AS STRASSE,
  RTRIM(PLZ) AS PLZ, RTRIM(ort) AS ORT,
  RTRIM(TELEFON1) AS TELEFON1, RTRIM(TELEFON2) AS TELEFON2, RTRIM(MOBILTEL) AS MOBILTEL, RTRIM(EMAIL) AS EMAIL
FROM dbo.KUNDSTAMM WITH (READCOMMITTED)
WHERE KUNDNR = @nr;`;

export function toCustomerDetail(row: Record<string, unknown>): HiwCustomerDetail {
  const hausnummer = clean(row.HAUSNUMMER);
  return {
    kundnr: Number(row.KUNDNR),
    name: clean(row.NAME),
    vorname: clean(row.VORNAME),
    firma: clean(row.FIRMA),
    // strasse ist in HIW aus Straßenname und Hausnummer berechnet; nur wenn der Name fehlt, die ganze Straße nehmen
    strasse: clean(row.STRASSENNAME) ?? clean(row.STRASSE),
    hausnummer: clean(row.STRASSENNAME) ? hausnummer : null,
    plz: clean(row.PLZ),
    ort: clean(row.ORT),
    telefon1: clean(row.TELEFON1),
    telefon2: clean(row.TELEFON2),
    mobil: clean(row.MOBILTEL),
    email: clean(row.EMAIL),
  };
}

/** Positionen je Abruf; Kunden mit mehr laden in der App ältere nach */
export const KARTEI_PAGE = 200;

/**
 * Kartei eines Kunden wie in HIW: Positionen aus Rechnungen (R) und Lieferscheinen (L), neueste zuerst.
 * Ein Lieferschein, der schon abgerechnet ist (Verweis aus einer Rechnungsposition), erscheint nur als Rechnung.
 * Einer mehr als KARTEI_PAGE, damit man sieht, ob es weitere gibt.
 */
export const KARTEI_SQL = `SET LOCK_TIMEOUT 3000;
SELECT v.VDATUM AS DATUM, RTRIM(v.FABRIKAT) AS FABRIKAT, RTRIM(vi.BEZ) AS BEZ, v.MENGE AS MENGE, v.ART AS ART
FROM dbo.RECHBUCH r WITH (READCOMMITTED)
JOIN dbo.VERKAUF v WITH (READCOMMITTED) ON v.RECHNR = r.RECHNR
JOIN dbo.VERKAUFINFO vi WITH (READCOMMITTED) ON vi.RECHNR = v.RECHNR AND vi.NR = v.NR
WHERE r.KUNDNR = @nr AND v.ART IN ('R','L')
  AND NOT (v.ART = 'L' AND EXISTS (
    SELECT 1 FROM dbo.VERKAUFREF x WITH (READCOMMITTED)
    JOIN dbo.VERKAUF re WITH (READCOMMITTED) ON re.RECHNR = x.RECHNR AND re.NR = x.NR
    WHERE x.REFRECHNR = v.RECHNR AND x.REFNR = v.NR AND re.ART = 'R'))
ORDER BY v.VDATUM DESC, v.RECHNR DESC, v.NR
OFFSET @off ROWS FETCH NEXT ${KARTEI_PAGE + 1} ROWS ONLY;`;

/** Datum aus SQL Server (tedious liefert UTC) als „JJJJ-MM-TT“ */
function isoDate(v: unknown) {
  if (!(v instanceof Date) || Number.isNaN(v.getTime())) return null;
  return v.toISOString().slice(0, 10);
}

export function toKarteiItem(row: Record<string, unknown>): HiwKarteiItem {
  const fabrikat = clean(row.FABRIKAT);
  let bez = clean(row.BEZ)?.replace(/\s+/g, " ") ?? "";
  // Die Bezeichnung beginnt oft mit dem Fabrikat („Sonos Arc“ bei Fabrikat „Sonos“): das steht schon daneben
  if (fabrikat && bez.toLowerCase().startsWith(fabrikat.toLowerCase()) && /^[\s,:\-–]/.test(bez.slice(fabrikat.length))) {
    const rest = bez.slice(fabrikat.length).replace(/^[\s,:\-–]+/, "");
    if (rest) bez = rest;
  }
  const n = typeof row.MENGE === "number" ? row.MENGE : Number(row.MENGE);
  return {
    datum: isoDate(row.DATUM),
    fabrikat,
    bezeichnung: bez,
    menge: row.MENGE == null || !Number.isFinite(n) ? null : Math.round(n * 1000) / 1000,
    art: clean(row.ART) ?? "",
  };
}

/**
 * Offene Auftragspositionen. ART U = Auftrag (Angebote sind A). Ob eine Position offen ist, rechnet HIW selbst in
 * verkaufberechnet aus (btyp 1, bmengeist0 = 0; bmenge = Restmenge): Teillieferungen, Teilrechnungen und
 * „manuell erledigt“ sind darin schon berücksichtigt.
 */
export function openOrdersSql(byCustomer: boolean) {
  return `SET LOCK_TIMEOUT 3000;
SELECT r.RECHNR AS AUFTRAGSNR, RTRIM(r.rechnr2) AS BELEGNR, v.NR AS POS, v.VDATUM AS DATUM,
  RTRIM(v.FABRIKAT) AS FABRIKAT, RTRIM(vi.BEZ) AS BEZ, vb.bmenge AS MENGE, v.MENGE AS BESTELLT,
  k.KUNDNR AS KUNDNR, RTRIM(k.NAME) AS NAME, RTRIM(k.VORNAME) AS VORNAME, RTRIM(k.FIRMA) AS FIRMA,
  RTRIM(k.strasse) AS STRASSE, RTRIM(k.PLZ) AS PLZ, RTRIM(k.ort) AS ORT,
  RTRIM(k.TELEFON1) AS TELEFON1, RTRIM(k.TELEFON2) AS TELEFON2, RTRIM(k.MOBILTEL) AS MOBILTEL, RTRIM(k.EMAIL) AS EMAIL
FROM dbo.verkaufberechnet vb WITH (READCOMMITTED)
JOIN dbo.VERKAUF v WITH (READCOMMITTED) ON v.RECHNR = vb.rechnr AND v.NR = vb.nr AND v.ART = 'U'
JOIN dbo.RECHBUCH r WITH (READCOMMITTED) ON r.RECHNR = v.RECHNR
JOIN dbo.KUNDSTAMM k WITH (READCOMMITTED) ON k.KUNDNR = r.KUNDNR
LEFT JOIN dbo.VERKAUFINFO vi WITH (READCOMMITTED) ON vi.RECHNR = v.RECHNR AND vi.NR = v.NR
WHERE vb.btyp = 1 AND vb.bmengeist0 = 0${byCustomer ? " AND r.KUNDNR = @nr" : ""}
ORDER BY v.VDATUM DESC, v.RECHNR DESC, v.NR;`;
}

/** Zeilen aus openOrdersSql zu Aufträgen zusammenfassen; die Reihenfolge bleibt */
export function toOrders(rows: Record<string, unknown>[]): HiwOrder[] {
  const orders = new Map<number, HiwOrder>();
  for (const row of rows) {
    const nr = Number(row.AUFTRAGSNR);
    let order = orders.get(nr);
    if (!order) {
      order = { auftragsnr: nr, belegnr: clean(row.BELEGNR), datum: isoDate(row.DATUM), kunde: toCustomer(row), positionen: [] };
      orders.set(nr, order);
    }
    const { fabrikat, bezeichnung, menge } = toKarteiItem(row);
    order.positionen.push({ pos: Number(row.POS), fabrikat, bezeichnung, menge, bestellt: toKarteiItem({ MENGE: row.BESTELLT }).menge,
      einheit: unitOf(bezeichnung) });
  }
  return [...orders.values()];
}

/** Kabel und Leerrohr verkauft HIW nach Metern, kennzeichnet das aber nicht; bekannte Bezeichnungen reichen als Vorgabe */
export function unitOf(bezeichnung: string): HiwUnit {
  return /meterware|\bslip\s*\d|koaxialkabel|leerrohr|installation cable/i.test(bezeichnung) ? "m" : "Stk";
}

/**
 * Meistverkaufte Artikel der letzten zwei Jahre als Vorschläge für den Lieferschein, nach Zahl der Rechnungen (einzelne
 * Großabnahmen sollen nicht vorne stehen). Unter „Jokesch“ führt HIW Arbeitszeit und Pauschalen, ohne Fabrikat
 * Werkstatttexte, unter „SONSTIGE“ Sammelposten.
 */
export const ARTICLES_SQL = `SET LOCK_TIMEOUT 3000;
SELECT TOP 300 RTRIM(v.FABRIKAT) AS FABRIKAT, RTRIM(vi.BEZ) AS BEZ, COUNT(DISTINCT v.RECHNR) AS BELEGE
FROM dbo.VERKAUF v WITH (READCOMMITTED)
JOIN dbo.VERKAUFINFO vi WITH (READCOMMITTED) ON vi.RECHNR = v.RECHNR AND vi.NR = v.NR
WHERE v.ART = 'R' AND v.MENGE > 0 AND v.VDATUM >= DATEADD(year, -2, GETDATE())
  AND RTRIM(v.FABRIKAT) NOT IN ('', 'Jokesch', 'SONSTIGE') AND vi.BEZ NOT LIKE '%Pre-Config%'
GROUP BY RTRIM(v.FABRIKAT), RTRIM(vi.BEZ)
HAVING COUNT(DISTINCT v.RECHNR) >= 3
ORDER BY BELEGE DESC, FABRIKAT, BEZ;`;

export function toArticle(row: Record<string, unknown>): HiwArticle | null {
  const { fabrikat, bezeichnung } = toKarteiItem(row);
  return fabrikat && bezeichnung ? { name: `${fabrikat} ${bezeichnung}`, unit: unitOf(bezeichnung) } : null;
}

/** Höchstzahl Aufträge je Suche */
export const MAX_ORDERS = 100;

/** Groß/klein, Umlaute und Akzente angleichen („Verstärker“ = „verstarker“) */
const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase().replace(/ß/g, "ss");

/**
 * Suche in den offenen Aufträgen: Jedes Wort muss im Auftrag vorkommen (Auftrags- oder Kundennummer, Name, Firma,
 * Anschrift, Fabrikat oder Bezeichnung einer Position). Ohne Suchwort alle.
 */
export function filterOrders(orders: HiwOrder[], query: string) {
  const words = fold(query).split(/[\s,;]+/).filter(Boolean);
  if (words.length === 0) return orders;
  return orders.filter((o) => {
    const k = o.kunde;
    const text = fold([o.auftragsnr, o.belegnr, k.kundnr, k.name, k.firma, k.strasse, k.plz, k.ort,
      ...o.positionen.flatMap((p) => [p.fabrikat, p.bezeichnung])].filter((x) => x != null).join("\n"));
    return words.every((w) => text.includes(w));
  });
}

/**
 * Unterkategorien des HIW-Kalenders; die Farbe eines Termins in HIW kommt aus terminen.KategorieNr.
 * Das Lesekonto darf nur diese drei Spalten lesen (kein SELECT *). farbe ist eine Zahl 0x00BBGGRR.
 */
export const CATEGORIES_SQL = `SET LOCK_TIMEOUT 3000;
SELECT nr AS NR, RTRIM(bez) AS NAME, farbe AS FARBE
FROM dbo.termin_kategoriendetail WITH (READCOMMITTED)
WHERE RTRIM(bez) <> ''
ORDER BY bez;`;

export function toCategory(row: Record<string, unknown>): HiwCategory | null {
  const nr = Number(row.NR);
  const name = clean(row.NAME);
  if (!Number.isInteger(nr) || nr <= 0 || !name) return null;
  return { nr, name, color: hiwColor(row.FARBE) };
}

/** Nächtlich gefüllte Tabelle auf dem HIW-Server, enthält nur Kunden mit Stufe (siehe docs/hiw.md) */
export const TIERS_SQL = `SET LOCK_TIMEOUT 3000;
SELECT kundnr AS KUNDNR, stufe AS STUFE FROM HIW_AI.hiw.kunden_stufe WITH (READCOMMITTED);`;

export function toTier(v: unknown): HiwTier | null {
  return ({ 1: "bronze", 2: "silber", 3: "gold" } as const)[Number(v) as 1 | 2 | 3] ?? null;
}

export interface HiwSqlOptions {
  host: string;
  port: number;
  database: string;
  user: string;
  password: string;
  /** Festes Zertifikat des HIW-Servers (PEM); fehlt es, wird die Gegenstelle nicht geprüft */
  certificate?: string;
}

/**
 * Verschlüsselung zu HIW. Mit hinterlegtem Zertifikat gilt nur genau dieses, sonst könnte sich im LAN jemand als
 * HIW-Server ausgeben und das Lese-Passwort abfangen. Der Name kommt aus dem Zertifikat, weil HIW über die IP angesprochen wird.
 */
export function hiwTls(certificate?: string) {
  if (!certificate) return { encrypt: true, trustServerCertificate: true };
  const cert = new X509Certificate(certificate);
  const serverName = cert.subjectAltName?.match(/DNS:([^,\s]+)/)?.[1] ?? cert.subject.match(/^CN=(.+)$/m)?.[1];
  if (!serverName) throw new Error("Im HIW-Zertifikat steht kein Servername");
  return { encrypt: true, trustServerCertificate: false, serverName, cryptoCredentialsDetails: { ca: certificate } };
}

/**
 * Liest Kunden direkt aus dem SQL Server von HIW, mit einem eigenen Konto, das nur lesen darf.
 * Jede Suche öffnet eine kurze Verbindung (wenige Mitarbeiter, seltene Suchen).
 */
export class HiwSqlCustomers implements HiwCustomerProvider {
  constructor(private opts: HiwSqlOptions) {
    hiwTls(opts.certificate); // unbrauchbares Zertifikat gleich beim Start melden
  }

  get verified() {
    return !!this.opts.certificate;
  }

  /** Das Zertifikat liegt als `hiw_sql_cert.pem` neben der Passwortdatei (siehe docs/hiw.md). */
  static async fromEnv(o: Omit<HiwSqlOptions, "password" | "certificate"> & { passwordFile: string }) {
    const password = (await readFile(o.passwordFile, "utf8")).trim();
    if (!password) throw new Error(`Passwortdatei ${o.passwordFile} ist leer`);
    const certificate = await readFile(path.join(path.dirname(o.passwordFile), "hiw_sql_cert.pem"), "utf8").catch((e: NodeJS.ErrnoException) => {
      if (e.code === "ENOENT") return undefined;
      throw e;
    });
    return new HiwSqlCustomers({ ...o, password, certificate });
  }

  async search(query: string): Promise<HiwCustomer[]> {
    const words = searchWords(query);
    if (words.length === 0) return [];
    const conn = await this.connect();
    try {
      return await new Promise<HiwCustomer[]>((resolve, reject) => {
        const rows: HiwCustomer[] = [];
        const req = new Request(searchSql(words), (err) => (err ? reject(err) : resolve(rows)));
        words.forEach((w, i) => req.addParameter(`w${i}`, TYPES.NVarChar, `%${likeEscape(w)}%`));
        // für die Sortierung nach Treffergüte (erstes Wort)
        req.addParameter("x0", TYPES.NVarChar, words[0]);
        req.addParameter("p0", TYPES.NVarChar, `${likeEscape(words[0]!)}%`);
        req.addParameter("s0", TYPES.NVarChar, `% ${likeEscape(words[0]!)}%`);
        if (words.length === 1 && /^\d{1,9}$/.test(words[0]!)) req.addParameter("nr", TYPES.Int, Number(words[0]));
        req.on("row", (cols) => {
          const row: Record<string, unknown> = {};
          for (const c of cols) row[c.metadata.colName] = c.value;
          rows.push(toCustomer(row));
        });
        conn.execSql(req);
      });
    } catch (e) {
      throw new HiwError(502, `HIW-Kundensuche fehlgeschlagen: ${(e as Error).message}`);
    } finally {
      conn.close();
    }
  }

  /** Unterkategorien des HIW-Kalenders mit Farbe (nur lesen) */
  async categories(): Promise<HiwCategory[]> {
    const userMessage = "Die Farben aus HIW sind gerade nicht abrufbar.";
    let conn: Connection;
    try {
      conn = await this.connect();
    } catch (e) {
      throw new HiwError(502, (e as Error).message, userMessage);
    }
    try {
      return await new Promise<HiwCategory[]>((resolve, reject) => {
        const rows: HiwCategory[] = [];
        const req = new Request(CATEGORIES_SQL, (err) => (err ? reject(err) : resolve(rows)));
        req.on("row", (cols) => {
          const row: Record<string, unknown> = {};
          for (const c of cols) row[c.metadata.colName] = c.value;
          const cat = toCategory(row);
          if (cat) rows.push(cat);
        });
        conn.execSql(req);
      });
    } catch (e) {
      throw new HiwError(502, `HIW-Farben nicht lesbar: ${(e as Error).message}`, userMessage);
    } finally {
      conn.close();
    }
  }

  /** Kunde mit allen Kontaktfeldern (nur lesen) */
  async customer(kundnr: number): Promise<HiwCustomerDetail | null> {
    const rows = await this.query(CUSTOMER_SQL, { nr: kundnr }, toCustomerDetail, "Der Kunde ist gerade nicht aus HIW abrufbar.");
    return rows[0] ?? null;
  }

  /** Kartei eines Kunden, neueste zuerst (nur lesen) */
  async kartei(kundnr: number, offset: number): Promise<HiwKarteiPage> {
    const rows = await this.query(KARTEI_SQL, { nr: kundnr, off: offset }, toKarteiItem, "Die Kartei ist gerade nicht aus HIW abrufbar.");
    return { items: rows.slice(0, KARTEI_PAGE), more: rows.length > KARTEI_PAGE };
  }

  /** Offene Aufträge (nur lesen) */
  async openOrders(kundnr?: number): Promise<HiwOrder[]> {
    const params: Record<string, number> = kundnr === undefined ? {} : { nr: kundnr };
    return toOrders(await this.query(openOrdersSql(kundnr !== undefined), params, (row) => row,
      "Die offenen Aufträge sind gerade nicht aus HIW abrufbar."));
  }

  /** Meistverkaufte Artikel (nur lesen) */
  async articles(): Promise<HiwArticle[]> {
    const rows = await this.query(ARTICLES_SQL, {}, toArticle, "Die Artikel sind gerade nicht aus HIW abrufbar.");
    return rows.filter((a) => a !== null);
  }

  /** Kundenstufen (nur lesen) */
  async tiers(): Promise<Map<number, HiwTier>> {
    const rows = await this.query(TIERS_SQL, {}, (r) => [Number(r.KUNDNR), toTier(r.STUFE)] as const, "Die Kundenstufen sind gerade nicht abrufbar.");
    return new Map(rows.filter((r): r is [number, HiwTier] => r[1] !== null));
  }

  /** Eine Abfrage mit ganzzahligen Parametern; jede Zeile wird mit map umgewandelt */
  private async query<T>(sql: string, params: Record<string, number>, map: (row: Record<string, unknown>) => T, userMessage: string) {
    let conn: Connection;
    try {
      conn = await this.connect();
    } catch (e) {
      throw new HiwError(502, (e as Error).message, userMessage);
    }
    try {
      return await new Promise<T[]>((resolve, reject) => {
        const rows: T[] = [];
        const req = new Request(sql, (err) => (err ? reject(err) : resolve(rows)));
        for (const [k, v] of Object.entries(params)) req.addParameter(k, TYPES.Int, v);
        req.on("row", (cols) => {
          const row: Record<string, unknown> = {};
          for (const c of cols) row[c.metadata.colName] = c.value;
          rows.push(map(row));
        });
        conn.execSql(req);
      });
    } catch (e) {
      throw new HiwError(502, `HIW-Abfrage fehlgeschlagen: ${(e as Error).message}`, userMessage);
    } finally {
      conn.close();
    }
  }

  private connect() {
    return new Promise<Connection>((resolve, reject) => {
      const conn = new Connection({
        server: this.opts.host,
        authentication: { type: "default", options: { userName: this.opts.user, password: this.opts.password } },
        options: {
          port: this.opts.port,
          database: this.opts.database,
          ...hiwTls(this.opts.certificate),
          connectTimeout: 5000,
          requestTimeout: 8000,
          readOnlyIntent: true,
        },
      });
      // Bricht die Verbindung ab (z. B. HIW-Neustart), meldet tedious das zusätzlich als Ereignis; ohne Empfänger
      // würde Node den ganzen App-Server beenden. Die laufende Abfrage bekommt den Fehler selbst.
      conn.on("error", () => {});
      conn.connect((err) => {
        if (err) reject(new HiwError(502, `HIW-Server nicht erreichbar: ${err.message}`));
        else resolve(conn);
      });
    });
  }
}

/**
 * Farbe aus HIW als „#RRGGBB“. HIW speichert Farben wie Delphi/Windows als Zahl im Format 0x00BBGGRR;
 * Texte wie „#RRGGBB“ oder „RRGGBB“ werden auch verstanden.
 */
export function hiwColor(v: unknown): string | null {
  if (typeof v === "number" || (typeof v === "string" && /^-?\d+$/.test(v.trim()))) {
    const n = Number(v);
    if (!Number.isInteger(n) || n < 0 || n > 0xffffff) return null;
    const r = n & 0xff, g = (n >> 8) & 0xff, b = (n >> 16) & 0xff;
    return "#" + [r, g, b].map((x) => x.toString(16).padStart(2, "0")).join("").toUpperCase();
  }
  if (typeof v === "string") {
    const m = v.trim().match(/^#?([0-9a-f]{6})$/i);
    return m ? `#${m[1]!.toUpperCase()}` : null;
  }
  return null;
}

/** Die 11 Terminfarben von Google Kalender (colorId 1–11) */
const GOOGLE_COLORS: [string, number, number, number][] = [
  ["1", 0x79, 0x86, 0xcb], ["2", 0x33, 0xb6, 0x79], ["3", 0x8e, 0x24, 0xaa], ["4", 0xe6, 0x7c, 0x73],
  ["5", 0xf6, 0xbf, 0x26], ["6", 0xf4, 0x51, 0x1e], ["7", 0x03, 0x9b, 0xe5], ["8", 0x61, 0x61, 0x61],
  ["9", 0x3f, 0x51, 0xb5], ["10", 0x0b, 0x80, 0x43], ["11", 0xd5, 0x00, 0x00],
];

/** Ähnlichste Google-Terminfarbe zu „#RRGGBB“ (wie der Abgleich HIW → Google) */
export function googleColorId(hex: string | null): string | undefined {
  const m = hex?.match(/^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i);
  if (!m) return undefined;
  const [r, g, b] = [m[1], m[2], m[3]].map((x) => parseInt(x!, 16)) as [number, number, number];
  let best = GOOGLE_COLORS[0]!;
  let bestDist = Infinity;
  for (const c of GOOGLE_COLORS) {
    const d = (c[1] - r) ** 2 + (c[2] - g) ** 2 + (c[3] - b) ** 2;
    if (d < bestDist) { best = c; bestDist = d; }
  }
  return best[0];
}

/** „#RRGGBB“ zur Google-Terminfarbe (colorId 1–11) */
export function googleColorHex(id: string | null | undefined): string | null {
  const c = GOOGLE_COLORS.find((g) => g[0] === id);
  return c ? "#" + c.slice(1).map((x) => (x as number).toString(16).padStart(2, "0")).join("").toUpperCase() : null;
}

/** Hält die Unterkategorien 10 Minuten vor, damit nicht jeder neue Termin HIW abfragt. */
export class HiwCategoryCache {
  private cached: { list: HiwCategory[]; until: number } | null = null;
  constructor(private provider: HiwCustomerProvider | null, private ttlMs = 10 * 60 * 1000) {}

  get available() {
    return !!this.provider?.categories;
  }

  async list(): Promise<HiwCategory[]> {
    if (!this.provider?.categories) {
      const msg = "Die HIW-Farben sind auf dem Server noch nicht eingerichtet.";
      throw new HiwError(503, msg, msg);
    }
    if (this.cached && this.cached.until > Date.now()) return this.cached.list;
    const list = await this.provider.categories();
    this.cached = { list, until: Date.now() + this.ttlMs };
    return list;
  }

  async find(nr: number) {
    return (await this.list()).find((c) => c.nr === nr) ?? null;
  }
}

/** Hält alle offenen Aufträge kurz vor (es sind wenige hundert), damit nicht jeder Buchstabe der Suche HIW abfragt. */
export class HiwOrderCache {
  private cached: { list: Promise<HiwOrder[]>; until: number } | null = null;
  constructor(private load: () => Promise<HiwOrder[]>, private ttlMs = 60 * 1000) {}

  list(): Promise<HiwOrder[]> {
    if (this.cached && this.cached.until > Date.now()) return this.cached.list;
    const entry = { list: this.load(), until: Date.now() + this.ttlMs };
    this.cached = entry;
    // Fehler nicht merken: die nächste Suche fragt neu
    entry.list.catch(() => { if (this.cached === entry) this.cached = null; });
    return entry.list;
  }
}

/**
 * Hält die Kundenstufen vor (sie ändern sich nur nachts). Sie sind Beiwerk: Fehlt die Tabelle oder antwortet HIW
 * nicht, bleiben Suche und Kundenseite ohne Stufe benutzbar, und es gilt der letzte bekannte Stand.
 */
export class HiwTierCache {
  private map = new Map<number, HiwTier>();
  private until = 0;
  private loading: Promise<void> | null = null;

  constructor(
    private provider: HiwCustomerProvider | null,
    private onError: (message: string) => void = () => {},
    private ttlMs = 10 * 60 * 1000,
    private maxWaitMs = 1500,
  ) {}

  private refresh() {
    this.loading ??= this.provider!.tiers!()
      .then((m) => { this.map = m; }, (e: Error) => this.onError(`Kundenstufen nicht lesbar: ${e.message}`))
      .finally(() => { this.until = Date.now() + this.ttlMs; this.loading = null; });
    return this.loading;
  }

  /** Stufe zu jedem Kunden ergänzen; wartet höchstens kurz auf HIW */
  async add<T extends { kundnr: number }>(customers: T[]): Promise<(T & { stufe: HiwTier | null })[]> {
    if (this.provider?.tiers && customers.length > 0 && this.until <= Date.now()) {
      let timer: NodeJS.Timeout | undefined;
      await Promise.race([this.refresh(), new Promise<void>((r) => { timer = setTimeout(r, this.maxWaitMs); })]);
      clearTimeout(timer);
    }
    return customers.map((c) => ({ ...c, stufe: this.map.get(c.kundnr) ?? null }));
  }
}

/** Hält die meistverkauften Artikel einen halben Tag vor. Ohne HIW kommen die Vorschläge nur aus den Lieferscheinen. */
export class HiwArticleCache {
  private articles: HiwArticle[] = [];
  private until = 0;
  private loading: Promise<void> | null = null;

  constructor(
    private provider: HiwCustomerProvider | null,
    private onError: (message: string) => void = () => {},
    private ttlMs = 12 * 60 * 60 * 1000,
    private retryMs = 10 * 60 * 1000,
    private maxWaitMs = 1500,
  ) {}

  private refresh() {
    this.loading ??= this.provider!.articles!()
      .then((a) => {
        this.articles = a;
        this.until = Date.now() + this.ttlMs;
      }, (e: Error) => {
        this.until = Date.now() + this.retryMs;
        this.onError(`Artikel aus HIW nicht lesbar: ${e.message}`);
      })
      .finally(() => { this.loading = null; });
    return this.loading;
  }

  /** Wartet höchstens kurz auf HIW, sonst gilt der letzte bekannte Stand */
  async list(): Promise<HiwArticle[]> {
    if (this.provider?.articles && this.until <= Date.now()) {
      let timer: NodeJS.Timeout | undefined;
      await Promise.race([this.refresh(), new Promise<void>((r) => { timer = setTimeout(r, this.maxWaitMs); })]);
      clearTimeout(timer);
    }
    return this.articles;
  }
}
