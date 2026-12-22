import { readFile } from "node:fs/promises";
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

/** Eine Unterkategorie aus dem HIW-Kalender; daran hängt in HIW die Farbe eines Termins. */
export interface HiwCategory {
  nr: number;
  name: string;
  /** „#RRGGBB“ oder null, wenn in HIW keine Farbe hinterlegt ist */
  color: string | null;
}

export interface HiwCustomerProvider {
  search(query: string): Promise<HiwCustomer[]>;
  /** Wählbare Unterkategorien (Farben) des HIW-Kalenders */
  categories?(): Promise<HiwCategory[]>;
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

export interface HiwSqlOptions {
  host: string;
  port: number;
  database: string;
  user: string;
  password: string;
}

/**
 * Liest Kunden direkt aus dem SQL Server von HIW, mit einem eigenen Konto, das nur lesen darf.
 * Jede Suche öffnet eine kurze Verbindung (wenige Mitarbeiter, seltene Suchen).
 */
export class HiwSqlCustomers implements HiwCustomerProvider {
  constructor(private opts: HiwSqlOptions) {}

  static async fromEnv(o: Omit<HiwSqlOptions, "password"> & { passwordFile: string }) {
    const password = (await readFile(o.passwordFile, "utf8")).trim();
    if (!password) throw new Error(`Passwortdatei ${o.passwordFile} ist leer`);
    return new HiwSqlCustomers({ ...o, password });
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

  private connect() {
    return new Promise<Connection>((resolve, reject) => {
      const conn = new Connection({
        server: this.opts.host,
        authentication: { type: "default", options: { userName: this.opts.user, password: this.opts.password } },
        options: {
          port: this.opts.port,
          database: this.opts.database,
          // Verschlüsselt anfragen; der HIW-Server hat nur ein selbst ausgestelltes Zertifikat im LAN
          encrypt: true,
          trustServerCertificate: true,
          connectTimeout: 5000,
          requestTimeout: 8000,
          readOnlyIntent: true,
        },
      });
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
