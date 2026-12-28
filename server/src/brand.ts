import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

/** Aussehen der Website für alles, was Kunden vom App-Server sehen (E-Mails, Absageseite) */
export const BRAND = { black: "#0a0a0b", card: "#141417", line: "#26262b", text: "#f4f5f7", muted: "#a2a7b0", blue: "#429cda" };

const here = path.dirname(fileURLToPath(import.meta.url));
const assets = path.resolve(here, here.includes(`${path.sep}dist${path.sep}`) ? "../../assets" : "../assets");
const load = (name: string) => readFileSync(path.join(assets, name));

/** Logo der Website, weiß auf Schwarz; die Datei ist dreimal so groß wie angezeigt */
export const LOGO = { png: load("logo.png"), width: 189, height: 20 };
export const FONTS = { regular: load("Poppins-Regular.woff2"), bold: load("Poppins-ExtraBold.woff2") };
