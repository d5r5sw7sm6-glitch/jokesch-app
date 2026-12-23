import { describe, expect, it, vi } from "vitest";
import { addressKey, LoginThrottle } from "../src/throttle.js";

describe("Bremse gegen Passwort-Raten", () => {
  it("fasst IPv6-Netze zusammen und lässt IPv4 unverändert", () => {
    expect(addressKey("203.0.113.7")).toBe("203.0.113.7");
    expect(addressKey("::ffff:203.0.113.7")).toBe("203.0.113.7");
    expect(addressKey("2001:db8:1:2::3")).toBe(addressKey("2001:0db8:0001:ffff:1:2:3:4"));
    expect(addressKey("2001:db8::1")).not.toBe(addressKey("2001:db8:1::1"));
  });

  it("begrenzt eine Adresse auch über viele Benutzernamen", () => {
    const t = new LoginThrottle();
    for (let i = 0; i < 50; i++) expect(t.take(`name${i}`, "203.0.113.7")).toBeTruthy();
    expect(t.take("noch-einer", "203.0.113.7")).toBeUndefined();
    expect(t.take("noch-einer", "198.51.100.4")).toBeTruthy();
  });

  it("zählt erfolgreiche Anmeldungen nicht und vergisst nach 15 Minuten", () => {
    vi.useFakeTimers();
    const t = new LoginThrottle();
    for (let i = 0; i < 100; i++) t.take("eva", "203.0.113.7")!.success();
    expect(t.size).toBe(0);
    for (let i = 0; i < 10; i++) t.take("eva", "203.0.113.7");
    expect(t.take("eva", "203.0.113.7")).toBeUndefined();
    vi.advanceTimersByTime(15 * 60_000 + 1);
    expect(t.take("eva", "203.0.113.7")).toBeTruthy();
    vi.useRealTimers();
  });

  it("nimmt einen Versuch zurück, ohne die übrigen zu vergessen", () => {
    const t = new LoginThrottle();
    for (let i = 0; i < 9; i++) t.take("eva", "203.0.113.7");
    t.take("eva", "203.0.113.7")!.cancel();
    expect(t.take("eva", "203.0.113.7")).toBeTruthy();
    expect(t.take("eva", "203.0.113.7")).toBeUndefined();
  });

  it("begrenzt Codes je Konto", () => {
    const t = new LoginThrottle();
    for (let i = 0; i < 10; i++) expect(t.takeCode("a")).toBe(true);
    expect(t.takeCode("a")).toBe(false);
    expect(t.takeCode("b")).toBe(true);
  });

  it("vergisst nach dem Aufheben nur die freigegebene Adresse", () => {
    const t = new LoginThrottle();
    for (const ip of ["203.0.113.7", "2001:db8:1:2::3", "198.51.100.4"]) for (let i = 0; i < 10; i++) t.take("eva", ip);
    t.forget("203.0.113.7");
    t.forget("2001:db8:1:2");
    expect(t.take("eva", "203.0.113.7")).toBeTruthy();
    expect(t.take("eva", "2001:db8:1:2::3")).toBeTruthy();
    expect(t.take("eva", "198.51.100.4")).toBeUndefined();
  });

  it("wächst nicht unbegrenzt", () => {
    const t = new LoginThrottle();
    for (let i = 0; i < 30_000; i++) t.take(`name${i}`, `10.${i >> 16}.${(i >> 8) & 255}.${i & 255}`);
    expect(t.size).toBeLessThanOrEqual(20_003);
  });
});
