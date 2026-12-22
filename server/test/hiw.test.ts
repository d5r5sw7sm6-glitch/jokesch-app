import Fastify from "fastify";
import { describe, expect, it } from "vitest";
import { likeEscape, searchSql, searchWords, toCustomer, type HiwCustomerProvider } from "../src/hiw.js";
import { hiwRoutes } from "../src/routes/hiw.js";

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
    expect(sql).toContain("TOP 150");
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
