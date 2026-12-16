import { OpenCloudError, SpaceRole, type OcPermission, type OcUser, type OpenCloud } from "../src/opencloud.js";

/** OpenCloud-Ersatz für Tests: Tokens sind einfach die Benutzernamen. */
export class FakeOpenCloud implements OpenCloud {
  users = new Map<string, OcUser>();
  spaces = new Map<string, { name: string; folders: string[]; perms: OcPermission[] }>();
  links: Array<{ driveId: string; folder: string; password: string }> = [];
  private n = 0;

  addUser(username: string, displayName = username) {
    const u = { id: `oc-${username}`, username, displayName, email: `${username}@example.test` };
    this.users.set(username, u);
    return u;
  }

  async me(token: string) {
    const u = this.users.get(token);
    if (!u) throw new OpenCloudError("invalid token", 401);
    return u;
  }

  async createProjectSpace(token: string, name: string) {
    const me = await this.me(token);
    const id = `drive-${++this.n}`;
    this.spaces.set(id, { name, folders: [], perms: [{ id: `perm-${++this.n}`, userId: me.id, roles: [SpaceRole.manager] }] });
    return { id, webUrl: `https://cloud.test/f/${id}` };
  }

  async createFolder(_t: string, driveId: string, folder: string) {
    this.spaces.get(driveId)!.folders.push(folder);
  }

  async listSpacePermissions(_t: string, driveId: string) {
    return [...this.spaces.get(driveId)!.perms];
  }

  async inviteToSpace(_t: string, driveId: string, userIds: string[], roleId: string) {
    for (const userId of userIds) this.spaces.get(driveId)!.perms.push({ id: `perm-${++this.n}`, userId, roles: [roleId] });
  }

  async removeSpacePermission(_t: string, driveId: string, permissionId: string) {
    const s = this.spaces.get(driveId)!;
    s.perms = s.perms.filter((p) => p.id !== permissionId);
  }

  async createFolderLink(_t: string, driveId: string, folder: string, opts: { password: string }) {
    this.links.push({ driveId, folder, password: opts.password });
    return { id: `link-${++this.n}`, url: `https://cloud.test/s/${this.n}` };
  }

  memberIds(driveId: string) {
    return this.spaces.get(driveId)!.perms.map((p) => p.userId).sort();
  }
}
