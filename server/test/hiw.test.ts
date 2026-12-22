import Fastify from "fastify";
import { describe, expect, it } from "vitest";
import {
  googleColorHex,
  googleColorId,
  hiwColor,
  HiwCategoryCache,
  likeEscape,
  searchSql,
  searchWords,
  toCategory,
  toCustomer,
  type HiwCustomerProvider,
} from "../src/hiw.js";
import { hiwRoutes } from "../src/routes/hiw.js";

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
