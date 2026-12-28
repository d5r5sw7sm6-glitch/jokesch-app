import { readFile } from "node:fs/promises";
import nodemailer from "nodemailer";

export interface Mail {
  to: string;
  subject: string;
  text: string;
  html: string;
  /** Angezeigter Absender, sonst „Jokesch App“ */
  fromName?: string;
  /** Wohin Antworten gehen, sonst an das Postfach der App */
  replyTo?: string;
  /** `cid`: Bild, das im HTML mit „cid:…“ erscheint und nicht als Anhang */
  attachments?: { filename: string; content: Buffer; contentType: string; cid?: string }[];
}

export interface Mailer {
  send(mail: Mail): Promise<void>;
}

/** Versand über das eigene Postfach (SMTP). Port 465 = TLS von Anfang an, sonst STARTTLS (Pflicht). */
export class SmtpMailer implements Mailer {
  private transport;

  constructor(private from: string, o: { host: string; port: number; user: string; password: string }) {
    this.transport = nodemailer.createTransport({
      host: o.host,
      port: o.port,
      secure: o.port === 465,
      requireTLS: o.port !== 465,
      auth: { user: o.user, pass: o.password },
      connectionTimeout: 10_000,
      greetingTimeout: 10_000,
      socketTimeout: 20_000,
    });
  }

  static async fromEnv(o: { host: string; port: number; user: string; from: string; passwordFile: string }) {
    const password = (await readFile(o.passwordFile, "utf8")).trim();
    if (!password) throw new Error(`Passwortdatei ${o.passwordFile} ist leer`);
    return new SmtpMailer(o.from, { ...o, password });
  }

  async send({ fromName, ...mail }: Mail) {
    await this.transport.sendMail({ from: { name: fromName ?? "Jokesch App", address: this.from }, ...mail });
  }
}
