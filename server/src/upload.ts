import type { FastifyReply, FastifyRequest } from "fastify";

/**
 * Upload-Routen erlauben große Inhalte, weil diese direkt weitergereicht werden. Alles andere (z. B. JSON)
 * würde vorher vollständig in den Arbeitsspeicher gelesen und wird deshalb abgelehnt.
 */
export async function onlyRawBody(req: FastifyRequest, reply: FastifyReply) {
  const type = (req.headers["content-type"] ?? "").split(";")[0].trim().toLowerCase();
  if (type !== "application/octet-stream") return reply.code(415).send({ error: "Bitte als application/octet-stream senden" });
}
