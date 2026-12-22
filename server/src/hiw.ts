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
