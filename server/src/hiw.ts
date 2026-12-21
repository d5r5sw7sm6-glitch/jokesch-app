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

export interface HiwCustomerProvider {
  search(query: string): Promise<HiwCustomer[]>;
}

export class HiwError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

/** Platzhalter für LIKE unschädlich machen: % _ [ werden wörtlich gesucht */
export function likeEscape(s: string) {
  return s.replace(/[[%_]/g, (c) => `[${c}]`);
}

/** Suchbegriff in Wörter zerlegen (höchstens 4, je höchstens 40 Zeichen) */
export function searchWords(query: string) {
  return query.trim().split(/\s+/).filter(Boolean).slice(0, 4).map((w) => w.slice(0, 40));
}

/**
 * SQL für die Suche: jedes Wort muss in Name, Vorname, Firma, Ort oder PLZ vorkommen.
 * Eine reine Zahl findet zusätzlich die Kundennummer.
 */
export function searchSql(words: string[]) {
  const conds = words.map(
    (_w, i) => `(NAME LIKE @w${i} OR VORNAME LIKE @w${i} OR FIRMA LIKE @w${i} OR ort LIKE @w${i} OR PLZ LIKE @w${i})`,
  );
  const byNumber = words.length === 1 && /^\d{1,9}$/.test(words[0]!) ? " OR KUNDNR = @nr" : "";
  return `SET LOCK_TIMEOUT 3000;
SELECT TOP 20 KUNDNR, RTRIM(NAME) AS NAME, RTRIM(VORNAME) AS VORNAME, RTRIM(FIRMA) AS FIRMA,
  RTRIM(strasse) AS STRASSE, RTRIM(PLZ) AS PLZ, RTRIM(ort) AS ORT,
  RTRIM(TELEFON1) AS TELEFON1, RTRIM(TELEFON2) AS TELEFON2, RTRIM(MOBILTEL) AS MOBILTEL, RTRIM(EMAIL) AS EMAIL
FROM dbo.KUNDSTAMM WITH (READCOMMITTED)
WHERE (${conds.join(" AND ")})${byNumber}
ORDER BY NAME, VORNAME;`;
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
