import { describe, expect, it } from "vitest";
import { HttpOpenCloud, SpaceRole } from "../src/opencloud.js";

function fakeFetch(handler: (method: string, url: string, body?: string) => Response) {
  const calls: Array<{ method: string; url: string; body?: string; auth?: string }> = [];
  const f = (async (url: string, init: RequestInit) => {
    const method = init.method ?? "GET";
    const body = init.body as string | undefined;
    calls.push({ method, url, body, auth: (init.headers as Record<string, string>).Authorization });
    return handler(method, url, body);
  }) as unknown as typeof fetch;
  return { f, calls };
}

describe("HttpOpenCloud", () => {
  it("liest den angemeldeten Benutzer", async () => {
    const { f, calls } = fakeFetch(() =>
      Response.json({ id: "u1", displayName: "Max M", mail: "max@x.de", onPremisesSamAccountName: "max" }),
    );
    const me = await new HttpOpenCloud("https://cloud.test", f).me("tok");
    expect(me).toEqual({ id: "u1", username: "max", displayName: "Max M", email: "max@x.de" });
    expect(calls[0]).toMatchObject({ url: "https://cloud.test/graph/v1.0/me", auth: "Bearer tok" });
  });

  it("ignoriert bereits vorhandene Ordner (405)", async () => {
    const { f } = fakeFetch(() => new Response("exists", { status: 405 }));
    await expect(new HttpOpenCloud("https://c", f).createFolder("t", "d$1", "Pläne")).resolves.toBeUndefined();
  });

  it("lädt Mitglieder als Bearbeiter ein", async () => {
    const { f, calls } = fakeFetch(() => new Response(null, { status: 200 }));
    await new HttpOpenCloud("https://c", f).inviteToSpace("t", "d1", ["a", "b"], SpaceRole.editor);
    expect(calls[0].url).toBe("https://c/graph/v1beta1/drives/d1/root/invite");
    expect(JSON.parse(calls[0].body!)).toEqual({
      roles: [SpaceRole.editor],
      recipients: [
        { objectId: "a", "@libre.graph.recipient.type": "user" },
        { objectId: "b", "@libre.graph.recipient.type": "user" },
      ],
    });
  });

  it("erstellt einen Freigabe-Link über die Datei-ID des Ordners", async () => {
    const { f, calls } = fakeFetch((method) =>
      method === "PROPFIND"
        ? new Response(`<d:multistatus><d:response><d:propstat><d:prop><oc:fileid>d1!abc</oc:fileid></d:prop></d:propstat></d:response></d:multistatus>`, { status: 207 })
        : Response.json({ id: "l1", link: { webUrl: "https://c/s/xyz" } }),
    );
    const link = await new HttpOpenCloud("https://c", f).createFolderLink("t", "d1", "Kunde", { password: "geheim-123" });
    expect(link).toEqual({ id: "l1", url: "https://c/s/xyz" });
    expect(calls[1].url).toBe("https://c/graph/v1beta1/drives/d1/items/d1!abc/createLink");
  });

  it("meldet Fehler mit Statuscode", async () => {
    const { f } = fakeFetch(() => new Response("nope", { status: 403 }));
    await expect(new HttpOpenCloud("https://c", f).createProjectSpace("t", "X")).rejects.toMatchObject({ status: 403 });
  });
});
