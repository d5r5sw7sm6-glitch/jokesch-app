import type { AppUser } from "./auth.js";
import type { Db } from "./db.js";
import type { HiwArticle } from "./hiw.js";

export interface Suggestions {
  products: HiwArticle[];
  works: string[];
}

/** Höchstzahl je Liste; die App zeigt die ersten und filtert beim Tippen */
export const MAX_SUGGESTIONS = 300;

/**
 * Was auf abgeschlossenen Lieferscheinen der letzten zwei Jahre stand, das Häufigste und Neueste zuerst: Jeder
 * Lieferschein zählt einmal, nach 90 Tagen nur noch halb. Eigene Einträge kommen immer, die der Kollegen erst ab zwei
 * Lieferscheinen, damit einmalige Texte (oft mit Namen) nicht bei allen erscheinen.
 */
function historySql(list: "products" | "works", text: "name" | "text") {
  return `WITH entries AS (
    SELECT n.id, n.created_by, n.finished_at, btrim(regexp_replace(e->>'${text}', '\\s+', ' ', 'g')) AS text, e->>'unit' AS unit
    FROM delivery_notes n
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(n.data->'${list}') = 'array' THEN n.data->'${list}' ELSE '[]' END) e
    WHERE n.status = 'fertig' AND n.finished_at > now() - interval '2 years'
  ), once AS (
    SELECT DISTINCT ON (id, lower(text)) * FROM entries WHERE text <> '' AND length(text) <= 200 ORDER BY id, lower(text)
  )
  SELECT (array_agg(text ORDER BY finished_at DESC))[1] AS text, (array_agg(unit ORDER BY finished_at DESC))[1] AS unit
  FROM once GROUP BY lower(text)
  HAVING count(*) >= 2 OR bool_or(created_by = $1)
  ORDER BY sum(power(0.5, extract(epoch FROM now() - finished_at) / 86400 / 90)) DESC, lower(text)
  LIMIT ${MAX_SUGGESTIONS}`;
}

/** Vorschläge aus der Historie, bei den Produkten danach die meistverkauften Artikel aus HIW */
export async function suggestions(db: Db, user: AppUser, articles: HiwArticle[]): Promise<Suggestions> {
  const [products, works] = await Promise.all([
    db.query(historySql("products", "name"), [user.id]),
    db.query(historySql("works", "text"), [user.id]),
  ]);
  const seen = new Set<string>();
  const all: HiwArticle[] = [
    ...products.rows.map((r) => ({ name: r.text as string, unit: r.unit === "m" ? "m" as const : "Stk" as const })),
    ...articles,
  ].filter((p) => !seen.has(p.name.toLowerCase()) && seen.add(p.name.toLowerCase()));
  return { products: all.slice(0, MAX_SUGGESTIONS), works: works.rows.map((r) => r.text as string) };
}

/** Was von einem HIW-Auftrag schon auf einem Lieferschein der App steht */
export interface OrderDelivery {
  auftragsnr: number;
  /** Position im Auftrag (`VERKAUF.NR`) */
  pos: number;
  menge: number;
  noteId: string;
  /** null = eigener Entwurf ohne Nummer */
  number: string | null;
}

/** Abgeschlossene Lieferscheine aller und eigene Entwürfe */
export async function orderDeliveries(db: Db, user: AppUser, orders: number[]): Promise<OrderDelivery[]> {
  const r = await db.query(
    `SELECT (p->'order'->>'auftragsnr')::int AS auftragsnr, (p->'order'->>'pos')::int AS pos, sum((p->>'amount')::numeric)::float8 AS menge,
       n.id AS "noteId", n.number
     FROM delivery_notes n
     CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(n.data->'products') = 'array' THEN n.data->'products' ELSE '[]' END) p
     WHERE (n.status = 'fertig' OR n.created_by = $1)
       AND jsonb_typeof(p->'order'->'auftragsnr') = 'number' AND jsonb_typeof(p->'order'->'pos') = 'number' AND jsonb_typeof(p->'amount') = 'number'
       AND p->'order'->'auftragsnr' = ANY ($2::jsonb[])
     GROUP BY 1, 2, n.id ORDER BY n.finished_at NULLS LAST, n.id, 2`,
    [user.id, orders.map((o) => JSON.stringify(o))],
  );
  return r.rows;
}
