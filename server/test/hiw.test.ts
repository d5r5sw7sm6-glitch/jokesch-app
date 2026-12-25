import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import net, { type AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import tls from "node:tls";
import Fastify from "fastify";
import { describe, expect, it } from "vitest";
import {
  ARTICLES_SQL,
  googleColorHex,
  googleColorId,
  hiwColor,
  HiwArticleCache,
  HiwCategoryCache,
  HiwSqlCustomers,
  hiwTls,
  HiwTierCache,
  TIERS_SQL,
  toArticle,
  toTier,
  unitOf,
  type HiwTier,
  KARTEI_SQL,
  toCustomerDetail,
  toKarteiItem,
  likeEscape,
  searchSql,
  searchWords,
  toCategory,
  toCustomer,
  filterOrders,
  HiwOrderCache,
  openOrdersSql,
  toOrders,
  type HiwCustomerProvider,
} from "../src/hiw.js";
import { hiwRoutes } from "../src/routes/hiw.js";

describe("Verbindung zu HIW", () => {
  /** Selbst ausgestelltes Zertifikat, wie es auf dem HIW-Server liegt */
  const selfSigned = () => {
    const dir = mkdtempSync(path.join(tmpdir(), "hiw-cert-"));
    const [key, cert] = [path.join(dir, "key.pem"), path.join(dir, "cert.pem")];
    execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=HIW-Test",
      "-addext", "subjectAltName=DNS:HIW-Test", "-keyout", key, "-out", cert], { stdio: "ignore" });
    return { key: readFileSync(key, "utf8"), cert: readFileSync(cert, "utf8") };
  };

  it("nimmt mit hinterlegtem Zertifikat nur genau diesen Server an", async () => {
    const [real, fake] = [selfSigned(), selfSigned()];
    const o = hiwTls(real.cert);
    expect(o).toMatchObject({ encrypt: true, trustServerCertificate: false, serverName: "HIW-Test" });
    const connect = async (server: { key: string; cert: string }) => {
      const s = tls.createServer(server, (c) => { c.on("error", () => {}); c.end(); }).on("tlsClientError", () => {});
      await new Promise<void>((r) => s.listen(0, "127.0.0.1", r));
      try {
        return await new Promise<string>((resolve) => {
          // dieselben Angaben, mit denen tedious die Verschlüsselung aufbaut (message-io.js, startTls)
          const c = tls.connect({
            port: (s.address() as AddressInfo).port, host: "127.0.0.1", servername: o.serverName,
            secureContext: tls.createSecureContext(o.cryptoCredentialsDetails), rejectUnauthorized: !o.trustServerCertificate,
          }, () => { resolve("ok"); c.destroy(); });
          c.on("error", (e: NodeJS.ErrnoException) => resolve(e.code ?? e.message));
        });
      } finally {
        s.close();
      }
    };
    expect(await connect(real)).toBe("ok");
    expect(await connect(fake)).toMatch(/SELF_SIGNED|UNABLE|SIGNATURE/);
    expect(() => new HiwSqlCustomers({ host: "x", port: 1, database: "x", user: "x", password: "x", certificate: "kaputt" })).toThrow();
  });

  it("übersteht, dass HIW die Verbindung abbricht", async () => {
    const s = net.createServer((c) => { c.on("error", () => {}); c.once("data", () => c.destroy()); });
    await new Promise<void>((r) => s.listen(0, "127.0.0.1", r));
    const hiw = new HiwSqlCustomers({ host: "127.0.0.1", port: (s.address() as AddressInfo).port, database: "x", user: "x", password: "x" });
    await expect(hiw.categories()).rejects.toMatchObject({ status: 502 });
    await new Promise((r) => setTimeout(r, 100)); // ein unbehandeltes Ereignis käme erst danach und ließe den Test scheitern
    s.close();
  });
});

describe("HIW-Farben", () => {
  it("liest Farben als Windows-Zahl (BGR) oder Text", () => {
    expect(hiwColor(0xff8000)).toBe("#0080FF");
    expect(hiwColor("16744448")).toBe("#0080FF");
    expect(hiwColor("#18ebe6")).toBe("#18EBE6");
    expect(hiwColor(-1)).toBeNull();
    expect(hiwColor("rot")).toBeNull();
    expect(toCategory({ NR: 10006, NAME: " Montage ", FARBE: 0xffffff })).toEqual({ nr: 10006, name: "Montage", color: "#FFFFFF" });
    expect(toCategory({ NR: 0, NAME: "x" })).toBeNull();
  });

  it("wählt dieselbe Google-Farbe wie der Abgleich HIW → Google", () => {
    const expected: Record<string, string> = {
      "#0080FF": "7", "#18EBE6": "7", "#FF00FF": "3", "#8000FF": "3", "#FFFF00": "5", "#FF8080": "4",
      "#00FF00": "10", "#FFFFFF": "1", "#B5997D": "4", "#408080": "8", "#FF8040": "4",
    };
    for (const [hex, id] of Object.entries(expected)) expect([hex, googleColorId(hex)]).toEqual([hex, id]);
    expect(googleColorId(null)).toBeUndefined();
    expect(googleColorHex("7")).toBe("#039BE5");
    expect(googleColorHex(null)).toBeNull();
  });

  it("fragt HIW nur alle paar Minuten nach den Farben", async () => {
    let calls = 0;
    const cache = new HiwCategoryCache({ search: async () => [], categories: async () => (calls++, [{ nr: 1, name: "A", color: null }]) });
    expect(await cache.find(1)).toMatchObject({ name: "A" });
    expect(await cache.find(2)).toBeNull();
    expect(calls).toBe(1);
    await expect(new HiwCategoryCache(null).list()).rejects.toMatchObject({ status: 503 });
  });
});

describe("HIW-Kundensuche", () => {
  it("macht LIKE-Platzhalter unschädlich", () => {
    expect(likeEscape("100%_[x]")).toBe("100[%][_][[]x]");
  });

  it("zerlegt die Suche in höchstens 4 Wörter", () => {
    expect(searchWords("  Muster   Düsseldorf ")).toEqual(["Muster", "Düsseldorf"]);
    expect(searchWords("a b c d e")).toHaveLength(4);
    expect(searchWords("   ")).toEqual([]);
    expect(searchWords("Müller, Bahnhof;Köln")).toEqual(["Müller", "Bahnhof", "Köln"]);
    // Telefonnummer mit Trennzeichen bleibt eine Nummer, +49 wird zu 0
    expect(searchWords("0211 / 123-45")).toEqual(["021112345"]);
    expect(searchWords("+49 211 12345")).toEqual(["021112345"]);
    expect(searchWords("Müller 40212")).toEqual(["Müller", "40212"]);
  });

  it("baut nur Parameter ins SQL, nie den Suchtext", () => {
    const sql = searchSql(["O'Brien; DROP", "x"]);
    expect(sql).not.toContain("O'Brien");
    expect(sql).toContain("@w0");
    expect(sql).toContain("@w1");
    expect(sql).toContain("TOP 301");
    // genauer Nachname zuerst, dann Nachname beginnt damit, dann alphabetisch
    expect(sql).toMatch(/ORDER BY CASE WHEN NAME = @x0 THEN 1 WHEN NAME LIKE @p0 THEN 2[\s\S]*END, NAME, VORNAME, ort, strasse;/);
    expect(sql).toContain("strasse LIKE @w0");
    expect(sql).not.toContain("TELEFON1,' '");
    expect(searchSql(["021112345"])).toContain("MOBILTEL,' ',''");
    expect(sql).not.toContain("@nr");
    expect(searchSql(["12345"])).toContain("KUNDNR = @nr");
  });

  it("setzt Name aus Vorname/Name, sonst Firma", () => {
    expect(
      toCustomer({ KUNDNR: 7, NAME: "Muster ", VORNAME: "Erika", FIRMA: "", STRASSE: "Weg 1", PLZ: "40212", ORT: "Düsseldorf", TELEFON1: "", TELEFON2: "0211 1", MOBILTEL: null, EMAIL: "" }),
    ).toEqual({ kundnr: 7, name: "Erika Muster", firma: null, strasse: "Weg 1", plz: "40212", ort: "Düsseldorf", telefon: "0211 1", mobil: null, email: null });
    expect(toCustomer({ KUNDNR: 8, NAME: "", VORNAME: "", FIRMA: "Beispiel GmbH" }).name).toBe("Beispiel GmbH");
  });

  it("Route: 503 ohne Einrichtung, leere Liste bei zu kurzer Suche", async () => {
    const off = Fastify();
    hiwRoutes(off, null);
    expect((await off.inject({ url: "/hiw/customers?q=Mu" })).statusCode).toBe(503);

    const seen: string[] = [];
    const fake: HiwCustomerProvider = {
      search: async (q) => {
        seen.push(q);
        return [{ kundnr: 1, name: "Erika Muster", firma: null, strasse: null, plz: null, ort: null, telefon: null, mobil: null, email: null }];
      },
    };
    const on = Fastify();
    hiwRoutes(on, fake);
    expect((await on.inject({ url: "/hiw/customers?q=M" })).json()).toEqual([]);
    const res = await on.inject({ url: "/hiw/customers?q=%20Muster%20" });
    expect(res.statusCode).toBe(200);
    expect(res.json()[0].name).toBe("Erika Muster");
    expect(seen).toEqual(["Muster"]);
  });
});

describe("HIW-Kundenseite und Kartei", () => {
  it("trennt Straßenname und Hausnummer", () => {
    const row = { KUNDNR: 5, NAME: "Muster", VORNAME: "Erika", FIRMA: "", STRASSENNAME: "Musterallee", HAUSNUMMER: "12a", STRASSE: "Musterallee 12a",
      PLZ: "40210", ORT: "Düsseldorf", TELEFON1: "0211 1", TELEFON2: "", MOBILTEL: "0170 2", EMAIL: "e@example.com" };
    expect(toCustomerDetail(row)).toEqual({ kundnr: 5, name: "Muster", vorname: "Erika", firma: null, strasse: "Musterallee", hausnummer: "12a",
      plz: "40210", ort: "Düsseldorf", telefon1: "0211 1", telefon2: null, mobil: "0170 2", email: "e@example.com" });
    // Nummer steckt im Straßennamen oder nur die berechnete Straße ist da
    expect(toCustomerDetail({ ...row, STRASSENNAME: "Weg 3", HAUSNUMMER: "" })).toMatchObject({ strasse: "Weg 3", hausnummer: null });
    expect(toCustomerDetail({ ...row, STRASSENNAME: null, HAUSNUMMER: "9" })).toMatchObject({ strasse: "Musterallee 12a", hausnummer: null });
  });

  it("liest Kartei-Positionen", () => {
    const d = new Date(Date.UTC(2026, 10, 28));
    expect(toKarteiItem({ DATUM: d, FABRIKAT: "Sonos", BEZ: "Sonos Arc  Soundbar", MENGE: 1, ART: "R" }))
      .toEqual({ datum: "2026-11-28", fabrikat: "Sonos", bezeichnung: "Arc Soundbar", menge: 1, art: "R" });
    // Fabrikat nur abschneiden, wenn danach ein neues Wort beginnt
    expect(toKarteiItem({ DATUM: d, FABRIKAT: "LG", BEZ: "LGA Kabel", MENGE: 2, ART: "L" }).bezeichnung).toBe("LGA Kabel");
    expect(toKarteiItem({ DATUM: d, FABRIKAT: "Sony", BEZ: "Sony", MENGE: 1, ART: "R" }).bezeichnung).toBe("Sony");
    // Rückgabe negativ, Arbeitszeit mit Komma, ohne Fabrikat
    expect(toKarteiItem({ DATUM: null, FABRIKAT: "", BEZ: "Arbeitszeit", MENGE: 1.5000000001, ART: "R" }))
      .toEqual({ datum: null, fabrikat: null, bezeichnung: "Arbeitszeit", menge: 1.5, art: "R" });
    expect(toKarteiItem({ DATUM: d, FABRIKAT: "X", BEZ: "Rückgabe", MENGE: -1, ART: "R" }).menge).toBe(-1);
  });

  it("zeigt abgerechnete Lieferscheine nur als Rechnung und lädt seitenweise", () => {
    expect(KARTEI_SQL).toContain("r.KUNDNR = @nr");
    expect(KARTEI_SQL).toContain("v.ART IN ('R','L')");
    expect(KARTEI_SQL).toContain("x.REFRECHNR = v.RECHNR AND x.REFNR = v.NR AND re.ART = 'R'");
    expect(KARTEI_SQL).toMatch(/ORDER BY v.VDATUM DESC[\s\S]*OFFSET @off ROWS FETCH NEXT 201 ROWS ONLY;$/);
    // keine Preise
    expect(KARTEI_SQL).not.toMatch(/PREIS|\*/i);
  });

  it("Routen: Kunde, 404, Kartei mit offset, 503 ohne Einrichtung", async () => {
    const off = Fastify();
    hiwRoutes(off, { search: async () => [] });
    expect((await off.inject({ url: "/hiw/customers/5" })).statusCode).toBe(503);
    expect((await off.inject({ url: "/hiw/customers/5/kartei" })).statusCode).toBe(503);

    const offsets: number[] = [];
    const on = Fastify();
    hiwRoutes(on, {
      search: async () => [],
      customer: async (nr) => (nr === 5 ? toCustomerDetail({ KUNDNR: 5, NAME: "Muster" }) : null),
      kartei: async (_nr, offset) => (offsets.push(offset), { items: [], more: false }),
    });
    expect((await on.inject({ url: "/hiw/customers/5" })).json()).toMatchObject({ kundnr: 5, name: "Muster" });
    expect((await on.inject({ url: "/hiw/customers/6" })).statusCode).toBe(404);
    expect((await on.inject({ url: "/hiw/customers/5/kartei" })).json()).toEqual({ items: [], more: false });
    await on.inject({ url: "/hiw/customers/5/kartei?offset=200" });
    expect(offsets).toEqual([0, 200]);
  });
});

describe("Offene Aufträge", () => {
  const d = new Date(Date.UTC(2026, 11, 21));
  const kunde = { KUNDNR: 5, NAME: "Müller", VORNAME: "Erika", STRASSE: "Musterallee 12", PLZ: "40210", ORT: "Düsseldorf", TELEFON1: "0211 1" };
  const rows = [
    { AUFTRAGSNR: 70002, POS: 1, BELEGNR: "V-100002", DATUM: d, FABRIKAT: "Sonos", BEZ: "Sonos Arc", MENGE: 0.25, BESTELLT: 2, ...kunde },
    { AUFTRAGSNR: 70002, POS: 3, BELEGNR: "V-100002", DATUM: d, FABRIKAT: "", BEZ: "Verstärker anschließen", MENGE: 1, BESTELLT: 1, ...kunde },
    { AUFTRAGSNR: 70001, POS: 1, BELEGNR: "", DATUM: null, FABRIKAT: "LG", BEZ: null, MENGE: -1, BESTELLT: -1, KUNDNR: 6, NAME: "", FIRMA: "Musterbau GmbH" },
  ];

  it("liest nur offene Aufträge, keine Angebote und keine Preise", () => {
    for (const sql of [openOrdersSql(true), openOrdersSql(false)]) {
      expect(sql).toContain("v.ART = 'U'");
      expect(sql).toContain("vb.btyp = 1 AND vb.bmengeist0 = 0");
      expect(sql).not.toMatch(/PREIS|\*/i);
    }
    expect(openOrdersSql(true)).toContain("r.KUNDNR = @nr");
    expect(openOrdersSql(false)).not.toContain("@nr");
  });

  it("fasst Positionen je Auftrag zusammen", () => {
    const orders = toOrders(rows);
    expect(orders.map((o) => o.auftragsnr)).toEqual([70002, 70001]);
    expect(orders[0]).toMatchObject({ belegnr: "V-100002", datum: "2026-12-21", kunde: { kundnr: 5, name: "Erika Müller", ort: "Düsseldorf" } });
    expect(orders[0]!.positionen).toEqual([
      { pos: 1, fabrikat: "Sonos", bezeichnung: "Arc", menge: 0.25, bestellt: 2, einheit: "Stk" },
      { pos: 3, fabrikat: null, bezeichnung: "Verstärker anschließen", menge: 1, bestellt: 1, einheit: "Stk" },
    ]);
    expect(orders[1]).toMatchObject({ belegnr: null, datum: null, kunde: { name: "Musterbau GmbH" }, positionen: [{ bezeichnung: "", menge: -1 }] });
  });

  it("findet nach Nummer, Kunde und Gerät, auch gemischt und ohne Umlaute", () => {
    const orders = toOrders(rows);
    const find = (q: string) => filterOrders(orders, q).map((o) => o.auftragsnr);
    expect(find("")).toEqual([70002, 70001]);
    expect(find("70001")).toEqual([70001]);
    expect(find("v-100002")).toEqual([70002]);
    expect(find("muller sonos")).toEqual([70002]);
    expect(find("arc, verstarker")).toEqual([70002]);
    expect(find("Musterbau Sonos")).toEqual([]);
  });

  it("merkt sich die Liste kurz, Fehler aber nicht", async () => {
    let calls = 0;
    const cache = new HiwOrderCache(async () => {
      if (++calls === 1) throw new Error("weg");
      return [];
    });
    await expect(cache.list()).rejects.toThrow("weg");
    expect(await cache.list()).toEqual([]);
    await cache.list();
    expect(calls).toBe(2);
  });

  it("Routen: je Kunde, Suche, höchstens 100, 503 ohne Einrichtung", async () => {
    const off = Fastify();
    hiwRoutes(off, { search: async () => [] });
    expect((await off.inject({ url: "/hiw/customers/5/auftraege" })).statusCode).toBe(503);
    expect((await off.inject({ url: "/hiw/auftraege?q=x" })).statusCode).toBe(503);

    const many = toOrders(Array.from({ length: 101 }, (_, i) => ({ ...rows[0]!, AUFTRAGSNR: i + 1 })));
    const on = Fastify();
    hiwRoutes(on, { search: async () => [], openOrders: async (nr) => (nr === undefined ? many : toOrders(rows).filter((o) => o.kunde.kundnr === nr)) });
    expect((await on.inject({ url: "/hiw/customers/6/auftraege" })).json()).toMatchObject({ orders: [{ auftragsnr: 70001 }], more: false });
    const all = (await on.inject({ url: "/hiw/auftraege" })).json();
    expect([all.orders.length, all.more]).toEqual([100, true]);
    expect((await on.inject({ url: "/hiw/auftraege?q=gibtesnicht" })).json()).toEqual({ orders: [], more: false });
  });
});

describe("Artikel als Vorschläge", () => {
  it("nimmt nur Handelsartikel, keine Arbeitszeit und keine Preise", () => {
    expect(ARTICLES_SQL).toContain("NOT IN ('', 'Jokesch', 'SONSTIGE')");
    expect(ARTICLES_SQL).not.toMatch(/PREIS|\*/i);
    expect(toArticle({ FABRIKAT: "Sonos", BEZ: "Sonos Port schwarz" })).toEqual({ name: "Sonos Port schwarz", unit: "Stk" });
    expect(toArticle({ FABRIKAT: "Sonos", BEZ: null })).toBeNull();
  });

  it("erkennt bekannte Meterware", () => {
    expect(["Koaxialkabel Vollkupfer", "SLiP 14/2", "Leerrohr 32mm", "Phantomas Installation Cable 28/2/152"].map(unitOf)).toEqual(["m", "m", "m", "m"]);
    expect(["Patchkabel 1.0m WHT", "Antennenkabel 110db 2m"].map(unitOf)).toEqual(["Stk", "Stk"]);
  });

  it("merkt sich die Liste und kommt ohne HIW aus", async () => {
    let calls = 0;
    const list = [{ name: "Sonos Port", unit: "Stk" as const }];
    const warnings: string[] = [];
    const cache = new HiwArticleCache({ search: async () => [], articles: async () => { if (++calls === 1) throw new Error("weg"); return list; } },
      (m) => warnings.push(m), 60_000, 0);
    expect(await cache.list()).toEqual([]);
    expect(warnings).toEqual(["Artikel aus HIW nicht lesbar: weg"]);
    expect(await cache.list()).toEqual(list);
    await cache.list();
    expect(calls).toBe(2);
    expect(await new HiwArticleCache(null).list()).toEqual([]);
  });
});

describe("Kundenstufen", () => {
  const map = new Map<number, HiwTier>([[1, "gold"], [2, "bronze"]]);

  it("liest nur Nummer und Stufe, nie Beträge", () => {
    expect([1, 2, 3, 0, 4, null].map(toTier)).toEqual(["bronze", "silber", "gold", null, null, null]);
    expect(TIERS_SQL).toContain("SELECT kundnr AS KUNDNR, stufe AS STUFE FROM HIW_AI.hiw.kunden_stufe");
    expect(TIERS_SQL).not.toMatch(/umsatz|summe/i);
  });

  it("ergänzt die Stufe in Suche, Kundenseite und Liste", async () => {
    let calls = 0;
    const app = Fastify();
    hiwRoutes(app, {
      search: async () => [1, 7].map((KUNDNR) => toCustomer({ KUNDNR, NAME: "Muster" })),
      customer: async (KUNDNR) => toCustomerDetail({ KUNDNR, NAME: "Muster" }),
      tiers: async () => (calls++, map),
    });
    expect((await app.inject({ url: "/hiw/customers?q=Muster" })).json().map((c: { stufe: string }) => c.stufe)).toEqual(["gold", null]);
    expect((await app.inject({ url: "/hiw/customers/2" })).json()).toMatchObject({ kundnr: 2, stufe: "bronze" });
    expect((await app.inject({ url: "/hiw/customers/stufen?nr=2,9" })).json()).toEqual([{ kundnr: 2, stufe: "bronze" }, { kundnr: 9, stufe: null }]);
    expect(calls).toBe(1);
  });

  it("lässt Kunden ohne Stufe durch, wenn die Tabelle fehlt oder HIW hängt", async () => {
    const errors: string[] = [];
    const broken = new HiwTierCache({ search: async () => [], tiers: async () => { throw new Error("fehlt"); } }, (m) => errors.push(m));
    expect(await broken.add([{ kundnr: 1 }])).toEqual([{ kundnr: 1, stufe: null }]);
    await broken.add([{ kundnr: 1 }]);
    expect(errors).toHaveLength(1);
    const slow = new HiwTierCache({ search: async () => [], tiers: () => new Promise(() => {}) }, () => {}, 1000, 20);
    expect(await slow.add([{ kundnr: 1 }])).toEqual([{ kundnr: 1, stufe: null }]);
    expect(await new HiwTierCache(null).add([{ kundnr: 1 }])).toEqual([{ kundnr: 1, stufe: null }]);
  });

  it("behält nach einem Fehler den letzten Stand", async () => {
    let ok = true;
    const cache = new HiwTierCache({ search: async () => [], tiers: async () => { if (!ok) throw new Error("weg"); return map; } }, () => {}, 0);
    await cache.add([{ kundnr: 1 }]);
    ok = false;
    expect(await cache.add([{ kundnr: 1 }])).toEqual([{ kundnr: 1, stufe: "gold" }]);
  });
});
