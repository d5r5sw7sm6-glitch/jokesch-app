import { createSign } from "node:crypto";
import { readFile } from "node:fs/promises";
import { connect, type ClientHttp2Session } from "node:http2";

export interface PushMessage {
  /** Apples Kennung des Geräts */
  token: string;
  /** Gerät nutzt Apples Testumgebung (App aus Xcode installiert) */
  sandbox: boolean;
  payload: object;
}

export interface Pusher {
  /** false: Apple kennt das Gerät nicht mehr, der Eintrag kann weg */
  send(m: PushMessage): Promise<boolean>;
}

const HOSTS = { live: "https://api.push.apple.com", sandbox: "https://api.sandbox.push.apple.com" };
const GONE = ["Unregistered", "BadDeviceToken", "DeviceTokenNotForTopic", "ExpiredToken"];
const TIMEOUT_MS = 15_000;

/** Mitteilungen über Apples Push-Dienst (APNs), angemeldet mit dem .p8-Schlüssel aus dem Entwicklerkonto. */
export class ApplePush implements Pusher {
  private sessions = new Map<string, ClientHttp2Session>();
  private jwt: { value: string; until: number } | null = null;

  constructor(
    private key: { pem: string; keyId: string; teamId: string; topic: string },
    private hosts = HOSTS,
  ) {
    this.token(); // unbrauchbarer Schlüssel soll beim Start auffallen, nicht erst bei der ersten Mitteilung
  }

  static async fromFile(o: { file: string; keyId: string; teamId: string; topic: string }) {
    const pem = await readFile(o.file, "utf8").catch(() => { throw new Error(`Schlüsseldatei ${o.file} ist nicht lesbar.`); });
    return new ApplePush({ pem, keyId: o.keyId, teamId: o.teamId, topic: o.topic });
  }

  /** Apple nimmt ein Token höchstens 60 Minuten an und will es nicht öfter als alle 20 Minuten erneuert haben. */
  private token() {
    if (this.jwt && this.jwt.until > Date.now()) return this.jwt.value;
    const part = (o: object) => Buffer.from(JSON.stringify(o)).toString("base64url");
    const head = `${part({ alg: "ES256", kid: this.key.keyId })}.${part({ iss: this.key.teamId, iat: Math.floor(Date.now() / 1000) })}`;
    const signature = createSign("SHA256").update(head).sign({ key: this.key.pem, dsaEncoding: "ieee-p1363" });
    this.jwt = { value: `${head}.${signature.toString("base64url")}`, until: Date.now() + 45 * 60_000 };
    return this.jwt.value;
  }

  private session(host: string) {
    const open = this.sessions.get(host);
    if (open && !open.closed && !open.destroyed) return open;
    const s = connect(host);
    // Fehler landen bei der jeweiligen Anfrage; ohne diesen Empfänger würde der Server abstürzen
    s.on("error", () => {});
    s.on("goaway", () => s.close());
    s.setTimeout(10 * 60_000, () => s.close());
    s.unref();
    this.sessions.set(host, s);
    return s;
  }

  async send(m: PushMessage) {
    const { status, reason } = await this.request(m);
    if (status === 200) return true;
    if (status === 410 || GONE.includes(reason)) return false;
    throw new Error(`Apple lehnt die Mitteilung ab (${status} ${reason})`);
  }

  private request(m: PushMessage): Promise<{ status: number; reason: string }> {
    return new Promise((resolve, reject) => {
      const req = this.session(m.sandbox ? this.hosts.sandbox : this.hosts.live).request({
        ":method": "POST",
        ":path": `/3/device/${m.token}`,
        authorization: `bearer ${this.token()}`,
        "apns-topic": this.key.topic,
        "apns-push-type": "alert",
        "apns-expiration": String(Math.floor(Date.now() / 1000) + 86_400),
      });
      let status = 0;
      let body = "";
      req.setEncoding("utf8");
      req.setTimeout(TIMEOUT_MS, () => req.destroy(new Error("Apple antwortet nicht")));
      req.on("response", (h) => { status = Number(h[":status"]); });
      req.on("data", (d) => { body += d; });
      req.on("error", reject);
      req.on("close", () => reject(new Error("Verbindung zu Apple abgebrochen")));
      req.on("end", () => {
        let reason = "";
        try { reason = JSON.parse(body).reason ?? ""; } catch { /* leere Antwort = angenommen */ }
        resolve({ status, reason });
      });
      req.end(JSON.stringify(m.payload));
    });
  }
}
