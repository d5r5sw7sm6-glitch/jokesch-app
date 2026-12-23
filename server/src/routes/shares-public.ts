import type { FastifyInstance, FastifyReply } from "fastify";
import { blockedText, type AddressGuard } from "../address-guard.js";
import { LOGIN_BODY_LIMIT } from "../auth.js";
import type { Db } from "../db.js";
import { esc } from "../html.js";
import { sha256, verifyPassword } from "../password.js";
import { disposition, isImage, type Storage } from "../storage.js";

const sizeText = (n: number) =>
  n < 1024 ? `${n} B` : n < 1024 ** 2 ? `${(n / 1024).toFixed(0)} KB` : `${(n / 1024 ** 2).toFixed(1).replace(".", ",")} MB`;

/** Seite im Jokesch-Look (dunkel, Akzent #429CDA). */
function page(title: string, body: string) {
  return `<!doctype html><html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>${esc(title)}</title><style>
body{margin:0;background:#0A0A0B;color:#F4F5F7;font:300 16px/1.5 Poppins,system-ui,-apple-system,sans-serif}
main{max-width:720px;margin:0 auto;padding:40px 20px}
h1{font-weight:800;font-size:28px;margin:0 0 4px}.muted{color:#8A8F98}
.card{background:#111114;border:1px solid rgba(255,255,255,.09);border-radius:20px;padding:8px 0;margin-top:24px}
a.row{display:flex;justify-content:space-between;gap:12px;padding:14px 20px;color:#F4F5F7;text-decoration:none;border-top:1px solid rgba(255,255,255,.09)}
a.row:first-child{border-top:0}a.row:hover{background:rgba(66,156,218,.12)}a.row span:last-child{color:#8A8F98;white-space:nowrap}
input{width:100%;box-sizing:border-box;padding:14px;border-radius:14px;border:1px solid rgba(255,255,255,.15);background:#111114;color:#F4F5F7;font:inherit;margin:16px 0}
button{background:#429CDA;color:#F4F5F7;border:0;border-radius:20px;padding:14px 24px;font:600 16px Poppins,system-ui,sans-serif;cursor:pointer}
.err{color:#ff6b6b}</style></head><body><main>${body}</main></body></html>`;
}

interface ShareRow {
  id: string;
  folder: string;
  password_hash: string | null;
  expires_at: Date | null;
  project_folder: string | null;
  project_name: string;
  customer_name: string;
}

/** Öffentliche Kunden-Seite /s/<token>: Dateiliste und Downloads eines freigegebenen Ordners. */
export function publicShareRoutes(app: FastifyInstance, db: Db, storage: Storage, guard: AddressGuard) {
  app.addContentTypeParser("application/x-www-form-urlencoded", { parseAs: "string" }, (_req, body, done) => {
    done(null, Object.fromEntries(new URLSearchParams(body as string)));
  });

  async function find(token: string): Promise<ShareRow | undefined> {
    const r = await db.query(
      `SELECT s.id, s.folder, s.password_hash, s.expires_at, p.folder AS project_folder, p.name AS project_name,
              c.name AS customer_name
       FROM shares s JOIN projects p ON p.id = s.project_id JOIN customers c ON c.id = p.customer_id
       WHERE s.token = $1 AND (s.expires_at IS NULL OR s.expires_at > now())`,
      [token],
    );
    return r.rows[0];
  }

  const cookieName = (s: ShareRow) => `jk_${s.id.slice(0, 8)}`;
  const cookieValue = (s: ShareRow) => sha256(`${s.id}:${s.password_hash}`);

  function unlocked(s: ShareRow, cookies: string | undefined) {
    if (!s.password_hash) return true;
    const wanted = `${cookieName(s)}=${cookieValue(s)}`;
    return (cookies ?? "").split(/;\s*/).includes(wanted);
  }

  const notFound = (reply: FastifyReply) =>
    reply.code(404).type("text/html").send(page("Nicht gefunden",
      `<h1>Link nicht gültig</h1><p class="muted">Dieser Link ist abgelaufen oder wurde zurückgezogen.</p>`));

  function passwordForm(token: string, error = "") {
    return page("Geschützter Ordner", `<h1>Geschützter Ordner</h1>
<p class="muted">Bitte gib das Passwort ein, das du von Jokesch erhalten hast.</p>
${error ? `<p class="err">${esc(error)}</p>` : ""}
<form method="post" action="/s/${esc(token)}"><input type="password" name="password" autofocus required
 placeholder="Passwort" autocomplete="current-password"><button type="submit">Öffnen</button></form>`);
  }

  app.get<{ Params: { token: string } }>("/s/:token", async (req, reply) => {
    const s = await find(req.params.token);
    if (!s || !s.project_folder) return notFound(reply);
    if (!unlocked(s, req.headers.cookie)) return reply.type("text/html").send(passwordForm(req.params.token));
    const files = await storage.listRecursive(s.project_folder, s.folder).catch(() => []);
    const base = s.folder.replace(/\/$/, "");
    const rows = files
      .map((f) => {
        const rel = f.path.startsWith(`${base}/`) ? f.path.slice(base.length + 1) : f.path;
        return `<a class="row" href="/s/${esc(req.params.token)}/datei?path=${encodeURIComponent(rel)}">
<span>${esc(rel)}</span><span>${sizeText(f.size)}</span></a>`;
      })
      .join("");
    return reply.type("text/html").send(page(`${s.customer_name} – ${s.project_name}`,
      `<p class="muted">media@home Jokesch</p><h1>${esc(s.project_name)}</h1><p class="muted">${esc(s.customer_name)}</p>
<div class="card">${rows || `<p class="muted" style="padding:14px 20px;margin:0">Noch keine Dateien vorhanden.</p>`}</div>
${s.expires_at ? `<p class="muted">Dieser Link ist gültig bis ${new Date(s.expires_at).toLocaleDateString("de-DE")}.</p>` : ""}`));
  });

  app.post<{ Params: { token: string }; Body: { password?: string } }>("/s/:token", { bodyLimit: LOGIN_BODY_LIMIT }, async (req, reply) => {
    const s = await find(req.params.token);
    if (!s) return notFound(reply);
    if (!s.password_hash) return reply.redirect(`/s/${req.params.token}`, 303);
    const taken = await guard.take(req.ip, `link ${s.id}`);
    const form = (code: number, error: string) => reply.code(code).type("text/html").send(passwordForm(req.params.token, error));
    if (!taken.attempt) return form(429, blockedText(taken.until));
    if (!(await verifyPassword(String(req.body?.password ?? "").slice(0, 200), s.password_hash))) {
      await taken.attempt.wrong(`Kunden-Link ${s.customer_name} – ${s.project_name}`);
      await new Promise((r) => setTimeout(r, 800));
      return form(401, "Passwort ist falsch.");
    }
    await taken.attempt.success();
    return reply
      .header("set-cookie", `${cookieName(s)}=${cookieValue(s)}; Path=/s/${req.params.token}; HttpOnly; SameSite=Lax; Max-Age=86400`)
      .redirect(`/s/${req.params.token}`, 303);
  });

  app.get<{ Params: { token: string }; Querystring: { path?: string } }>("/s/:token/datei", async (req, reply) => {
    const s = await find(req.params.token);
    if (!s || !s.project_folder) return notFound(reply);
    if (!unlocked(s, req.headers.cookie)) return reply.redirect(`/s/${req.params.token}`, 303);
    const f = await storage.open(s.project_folder, `${s.folder}/${req.query.path ?? ""}`);
    return reply
      .header("content-type", f.type)
      .header("content-length", f.size)
      .header("content-disposition", disposition(f.name, isImage(f.name)))
      .send(f.stream);
  });
}
