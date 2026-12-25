/** Liefert das PDF der AGB, null = gerade nicht zu bekommen */
export type TermsProvider = () => Promise<Buffer | null>;

const MAX_BYTES = 10 * 1024 * 1024;
const FRESH_MS = 24 * 60 * 60 * 1000;

/**
 * Holt die AGB von der Website, damit immer die aktuelle Fassung mitgeht. Eine Fassung gilt einen Tag;
 * ist die Website nicht erreichbar, geht die zuletzt geladene mit.
 */
export function termsFromWebsite(url: string, warn: (message: string) => void = console.warn): TermsProvider {
  let last: { pdf: Buffer; at: number } | undefined;
  return async () => {
    if (last && Date.now() - last.at < FRESH_MS) return last.pdf;
    try {
      const r = await fetch(url, { signal: AbortSignal.timeout(10_000) });
      if (!r.ok) throw new Error(`Status ${r.status}`);
      const pdf = Buffer.from(await r.arrayBuffer());
      if (!isPdf(pdf)) throw new Error("keine PDF-Datei");
      if (pdf.length > MAX_BYTES) throw new Error("Datei zu groß");
      last = { pdf, at: Date.now() };
    } catch (e) {
      warn(`AGB nicht geladen: ${(e as Error).message}`);
    }
    return last?.pdf ?? null;
  };
}

export const isPdf = (data: Buffer) => data.subarray(0, 5).toString("latin1") === "%PDF-";
