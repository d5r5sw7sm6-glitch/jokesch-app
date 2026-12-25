import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { filterOrders, HiwOrderCache, HiwTierCache, MAX_ORDERS, type HiwCategoryCache, type HiwCustomerProvider } from "../hiw.js";

const searchQuery = z.object({ q: z.string().trim().max(120).default("") });
const kundnrParam = z.object({ kundnr: z.coerce.number().int().min(1).max(2147483647) });
const karteiQuery = z.object({ offset: z.coerce.number().int().min(0).max(100000).default(0) });
/** „1,2,3“: Kundennummern, höchstens 50 */
const tierQuery = z.object({ nr: z.string().regex(/^\d{1,9}(,\d{1,9}){0,49}$/, "Ungültige Kundennummern") });
const notReady = "Der Kundenstamm aus HIW ist auf dem Server noch nicht eingerichtet.";

/** Kundensuche in HIW, z. B. beim Anlegen eines Termins. Nur lesen. */
export function hiwRoutes(app: FastifyInstance, hiw: HiwCustomerProvider | null, categories?: HiwCategoryCache) {
  const tiers = new HiwTierCache(hiw, (m) => app.log.warn(m));
  const orders = hiw?.openOrders ? new HiwOrderCache(() => hiw.openOrders!()) : null;

  /** Farben (Unterkategorien) des HIW-Kalenders, z. B. für die Auswahl beim Benutzer und beim Termin */
  app.get("/hiw/categories", async (_req, reply) => {
    if (!categories?.available) {
      return reply.code(503).send({ error: "Die HIW-Farben sind auf dem Server noch nicht eingerichtet." });
    }
    return categories.list();
  });

  app.get("/hiw/customers", async (req, reply) => {
    if (!hiw) return reply.code(503).send({ error: "Die HIW-Kundensuche ist auf dem Server noch nicht eingerichtet." });
    const { q } = searchQuery.parse(req.query);
    if (q.length < 2) return [];
    return tiers.add(await hiw.search(q));
  });

  /** Stufen für schon bekannte Kunden (Liste „Zuletzt angesehen“): ?nr=1,2,3 */
  app.get("/hiw/customers/stufen", async (req) => {
    const { nr } = tierQuery.parse(req.query);
    return tiers.add(nr.split(",").map((n) => ({ kundnr: Number(n) })));
  });

  /** Kundenseite: alle Kontaktfelder eines Kunden */
  app.get("/hiw/customers/:kundnr", async (req, reply) => {
    if (!hiw?.customer) return reply.code(503).send({ error: notReady });
    const { kundnr } = kundnrParam.parse(req.params);
    const c = await hiw.customer(kundnr);
    if (!c) return reply.code(404).send({ error: "Diesen Kunden gibt es in HIW nicht." });
    return (await tiers.add([c]))[0];
  });

  /** Kartei eines Kunden (Rechnungen und Lieferscheine), neueste zuerst, seitenweise */
  app.get("/hiw/customers/:kundnr/kartei", async (req, reply) => {
    if (!hiw?.kartei) return reply.code(503).send({ error: notReady });
    const { kundnr } = kundnrParam.parse(req.params);
    const { offset } = karteiQuery.parse(req.query);
    return hiw.kartei(kundnr, offset);
  });

  /** Offene Aufträge eines Kunden, neueste zuerst */
  app.get("/hiw/customers/:kundnr/auftraege", async (req, reply) => {
    if (!hiw?.openOrders) return reply.code(503).send({ error: notReady });
    const { kundnr } = kundnrParam.parse(req.params);
    return { orders: await hiw.openOrders(kundnr), more: false };
  });

  /** Suche in allen offenen Aufträgen, z. B. im Termin; ohne Suchwort die neuesten */
  app.get("/hiw/auftraege", async (req, reply) => {
    if (!orders) return reply.code(503).send({ error: notReady });
    const { q } = searchQuery.parse(req.query);
    const found = filterOrders(await orders.list(), q);
    return { orders: found.slice(0, MAX_ORDERS), more: found.length > MAX_ORDERS };
  });
}
