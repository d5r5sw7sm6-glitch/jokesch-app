/**
 * Schmale Anbindung an die OpenCloud-APIs (LibreGraph + WebDAV).
 * Alle Aufrufe laufen mit dem Token des angemeldeten Mitarbeiters, damit
 * OpenCloud selbst prüft, was diese Person darf.
 *
 * Doku: https://docs.opencloud.eu/docs/dev/server/apis/http/graph/spaces
 */

export interface OcUser {
  id: string;
  username: string;
  displayName: string;
  email: string | null;
}

export interface OcSpace {
  id: string;
  webUrl: string | null;
}

export interface OcPermission {
  id: string;
  userId: string | null;
  roles: string[];
}

export interface OcShareLink {
  id: string;
  url: string;
}

/** Feste IDs der eingebauten Space-Rollen in OpenCloud ("unified roles"). */
export const SpaceRole = {
  viewer: "a8d5fe5e-96e3-418d-825b-534dbdf22b99",
  editor: "58c63c02-1d89-4572-916a-870abc5a1b7d",
  manager: "312c0871-5ef7-4b3a-85b6-0e4074c64049",
} as const;

export interface OpenCloud {
  me(token: string): Promise<OcUser>;
  createProjectSpace(token: string, name: string, description?: string): Promise<OcSpace>;
  createFolder(token: string, driveId: string, folder: string): Promise<void>;
  listSpacePermissions(token: string, driveId: string): Promise<OcPermission[]>;
  inviteToSpace(token: string, driveId: string, userIds: string[], roleId: string): Promise<void>;
  removeSpacePermission(token: string, driveId: string, permissionId: string): Promise<void>;
  createFolderLink(
    token: string,
    driveId: string,
    folder: string,
    opts: { password: string; expiresAt?: string; displayName?: string },
  ): Promise<OcShareLink>;
}

export class OpenCloudError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

export class HttpOpenCloud implements OpenCloud {
  constructor(
    private readonly baseUrl: string,
    private readonly fetchImpl: typeof fetch = fetch,
  ) {}

  private async call(token: string, method: string, path: string, body?: unknown, headers: Record<string, string> = {}) {
    const res = await this.fetchImpl(`${this.baseUrl}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${token}`,
        ...(body !== undefined && typeof body !== "string" ? { "Content-Type": "application/json" } : {}),
        ...headers,
      },
      body: body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body),
    });
    if (!res.ok) {
      const text = await res.text().catch(() => "");
      throw new OpenCloudError(`OpenCloud ${method} ${path}: ${res.status} ${text.slice(0, 300)}`, res.status);
    }
    return res;
  }

  async me(token: string): Promise<OcUser> {
    const r = (await (await this.call(token, "GET", "/graph/v1.0/me")).json()) as Record<string, unknown>;
    return {
      id: String(r.id),
      username: String(r.onPremisesSamAccountName ?? r.displayName ?? r.id),
      displayName: String(r.displayName ?? r.onPremisesSamAccountName ?? ""),
      email: (r.mail as string | undefined) ?? null,
    };
  }

  async createProjectSpace(token: string, name: string, description?: string): Promise<OcSpace> {
    const r = (await (
      await this.call(token, "POST", "/graph/v1.0/drives", { name, description, driveType: "project" })
    ).json()) as { id: string; webUrl?: string };
    return { id: r.id, webUrl: r.webUrl ?? null };
  }

  async createFolder(token: string, driveId: string, folder: string): Promise<void> {
    try {
      await this.call(token, "MKCOL", `/dav/spaces/${encodeURIComponent(driveId)}/${encodeURIComponent(folder)}`);
    } catch (e) {
      // 405 = Ordner existiert schon
      if (!(e instanceof OpenCloudError && e.status === 405)) throw e;
    }
  }

  async listSpacePermissions(token: string, driveId: string): Promise<OcPermission[]> {
    const r = (await (
      await this.call(token, "GET", `/graph/v1beta1/drives/${encodeURIComponent(driveId)}/root/permissions`)
    ).json()) as { value?: Array<{ id: string; roles?: string[]; grantedToV2?: { user?: { id?: string } } }> };
    return (r.value ?? []).map((p) => ({ id: p.id, userId: p.grantedToV2?.user?.id ?? null, roles: p.roles ?? [] }));
  }

  async inviteToSpace(token: string, driveId: string, userIds: string[], roleId: string): Promise<void> {
    if (userIds.length === 0) return;
    await this.call(token, "POST", `/graph/v1beta1/drives/${encodeURIComponent(driveId)}/root/invite`, {
      roles: [roleId],
      recipients: userIds.map((objectId) => ({ objectId, "@libre.graph.recipient.type": "user" })),
    });
  }

  async removeSpacePermission(token: string, driveId: string, permissionId: string): Promise<void> {
    await this.call(
      token,
      "DELETE",
      `/graph/v1beta1/drives/${encodeURIComponent(driveId)}/root/permissions/${encodeURIComponent(permissionId)}`,
    );
  }

  async createFolderLink(
    token: string,
    driveId: string,
    folder: string,
    opts: { password: string; expiresAt?: string; displayName?: string },
  ): Promise<OcShareLink> {
    const propfind = await this.call(
      token,
      "PROPFIND",
      `/dav/spaces/${encodeURIComponent(driveId)}/${encodeURIComponent(folder)}`,
      `<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns"><d:prop><oc:fileid/></d:prop></d:propfind>`,
      { Depth: "0", "Content-Type": "application/xml" },
    );
    const itemId = /<oc:fileid>([^<]+)<\/oc:fileid>/.exec(await propfind.text())?.[1];
    if (!itemId) throw new OpenCloudError(`Ordner ${folder} nicht gefunden`, 404);
    const r = (await (
      await this.call(
        token,
        "POST",
        `/graph/v1beta1/drives/${encodeURIComponent(driveId)}/items/${encodeURIComponent(itemId)}/createLink`,
        {
          type: "view",
          password: opts.password,
          expirationDateTime: opts.expiresAt,
          displayName: opts.displayName,
        },
      )
    ).json()) as { id: string; link?: { webUrl?: string } };
    return { id: r.id, url: r.link?.webUrl ?? "" };
  }
}
