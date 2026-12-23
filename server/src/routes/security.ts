import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import type { AddressGuard } from "../address-guard.js";
import { requireRight } from "../auth.js";
import type { Db } from "../db.js";
import { verifyPassword } from "../password.js";
import type { LoginThrottle } from "../throttle.js";
import type { TwoFactor } from "../two-factor.js";

const entry = z.enum(["own", "staff"]);
const password = z.string().min(1, "Bitte dein Passwort eingeben").max(200);

/** Sicherheit, nur für Administratoren: Zwei-Faktor-Anmeldung einrichten und gesperrte Adressen freigeben */
export function securityRoutes(app: FastifyInstance, db: Db, o: { guard: AddressGuard; twoFactor: TwoFactor; throttle: LoginThrottle }) {
  const { guard, twoFactor, throttle } = o;
  const admin = { preHandler: requireRight((u) => u.role === "admin") };

  /** Ein entsperrtes, fremdes Handy soll keine Schlüssel zeigen oder ändern können, deshalb hier noch einmal das Passwort. */
  async function confirmed(req: FastifyRequest, reply: FastifyReply, given: string): Promise<boolean> {
    const slot = throttle.take(`bestaetigen ${req.user.id}`, req.ip);
    if (!slot) {
      reply.code(429).send({ error: "Zu viele Fehlversuche. Bitte in 15 Minuten erneut versuchen." });
      return false;
    }
    const row = (await db.query("SELECT password_hash FROM users WHERE id = $1", [req.user.id])).rows[0];
    if (!(await verifyPassword(given, row?.password_hash))) {
      reply.code(400).send({ error: "Das Passwort ist falsch" });
      return false;
    }
    slot.success();
    return true;
  }

  app.get("/security/two-factor", admin, async (req) => twoFactor.status(req.user));

  /** Neuer Eintrag für die Authenticator-App; gilt erst nach /confirm */
  app.post("/security/two-factor/start", admin, async (req, reply) => {
    const b = z.object({ entry, password }).parse(req.body);
    if (!(await confirmed(req, reply, b.password))) return reply;
    return twoFactor.start(b.entry, req.user);
  });

  app.post("/security/two-factor/confirm", admin, async (req, reply) => {
    const b = z.object({ entry, code: z.string().max(40) }).parse(req.body);
    const done = await twoFactor.confirm(b.entry, req.user, b.code);
    return done ?? reply.code(400).send({ error: "Der Code stimmt nicht. Bitte den aktuellen Code aus der Authenticator-App eingeben." });
  });

  /** Gemeinsamen Eintrag „Mitarbeiter“ noch einmal zeigen, für die übrigen Administratoren */
  app.post("/security/two-factor/staff", admin, async (req, reply) => {
    const b = z.object({ password }).parse(req.body);
    if (!(await confirmed(req, reply, b.password))) return reply;
    return (await twoFactor.showStaff(req.user)) ?? reply.code(404).send({ error: "Der Eintrag „Mitarbeiter“ ist noch nicht eingerichtet" });
  });

  app.put("/security/two-factor/required", admin, async (req, reply) => {
    const b = z.object({ required: z.boolean(), password }).parse(req.body);
    if (!(await confirmed(req, reply, b.password))) return reply;
    const problem = await twoFactor.setRequired(req.user, b.required);
    if (problem) return reply.code(409).send({ error: problem });
    return twoFactor.status(req.user);
  });

  /** Eintrag eines anderen Administrators entfernen, z. B. nach verlorenem Handy */
  app.post("/security/two-factor/reset", admin, async (req, reply) => {
    const b = z.object({ userId: z.string().uuid(), password }).parse(req.body);
    if (b.userId.toLowerCase() === req.user.id) return reply.code(400).send({ error: "Den eigenen Eintrag kann nur ein anderer Administrator zurücksetzen" });
    if (!(await confirmed(req, reply, b.password))) return reply;
    await twoFactor.reset(b.userId.toLowerCase());
    return twoFactor.status(req.user);
  });

  app.get("/security/blocked-addresses", admin, async () => guard.list());

  app.post("/security/blocked-addresses/release", admin, async (req, reply) => {
    const { address } = z.object({ address: z.string().min(1).max(60) }).parse(req.body);
    if (!(await guard.release(address))) return reply.code(404).send({ error: "Diese Adresse ist nicht mehr gesperrt" });
    return { ok: true };
  });
}
