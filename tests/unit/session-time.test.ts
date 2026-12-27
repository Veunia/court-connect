import { describe, expect, test } from "bun:test";
import { isSessionFinished } from "../../src/lib/session-time";

const session = { session_date: "2026-12-27", end_time: "16:00:00" };

describe("isSessionFinished (heure de Paris, comme en base)", () => {
  test("avant, pendant et après la fin, en hiver (UTC+1)", () => {
    expect(isSessionFinished(session, new Date("2026-12-27T14:59:59Z"))).toBe(false);
    expect(isSessionFinished(session, new Date("2026-12-27T15:00:00Z"))).toBe(false);
    expect(isSessionFinished(session, new Date("2026-12-27T15:00:01Z"))).toBe(true);
  });

  test("en été (UTC+2)", () => {
    const summer = { session_date: "2026-07-10", end_time: "21:00:00" };
    expect(isSessionFinished(summer, new Date("2026-07-10T18:59:00Z"))).toBe(false);
    expect(isSessionFinished(summer, new Date("2026-07-10T19:01:00Z"))).toBe(true);
  });

  test("juste après minuit à Paris", () => {
    const early = { session_date: "2026-12-28", end_time: "01:00:00" };
    expect(isSessionFinished(early, new Date("2026-12-27T23:30:00Z"))).toBe(false);
    expect(isSessionFinished(session, new Date("2026-12-27T23:30:00Z"))).toBe(true);
  });

  test("les autres jours", () => {
    expect(isSessionFinished(session, new Date("2026-12-26T22:00:00Z"))).toBe(false);
    expect(isSessionFinished(session, new Date("2026-12-28T08:00:00Z"))).toBe(true);
  });
});
