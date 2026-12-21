import { describe, expect, it } from "vitest";
import { loadConfig } from "../src/config.js";

describe("Konfiguration", () => {
  it("akzeptiert leere optionale Werte aus .env", () => {
    const c = loadConfig({ DATABASE_URL: "postgres://x", PUBLIC_URL: "", GOOGLE_CALENDAR_ID: "" });
    expect(c.PUBLIC_URL).toBeUndefined();
    expect(loadConfig({ DATABASE_URL: "postgres://x", PUBLIC_URL: "https://app.example/" }).PUBLIC_URL).toBe("https://app.example");
  });
});
