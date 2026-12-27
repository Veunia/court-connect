const PARIS_CLOCK = new Intl.DateTimeFormat("en-GB", {
  timeZone: "Europe/Paris",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
  second: "2-digit",
  hourCycle: "h23",
});

/**
 * Vrai si la session est terminée, selon la même règle que `join_session` en base :
 * (session_date + end_time) < heure de Paris, quel que soit le fuseau de l'appareil.
 */
export function isSessionFinished(
  session: { session_date: string; end_time: string },
  now: Date,
): boolean {
  const p = Object.fromEntries(PARIS_CLOCK.formatToParts(now).map((x) => [x.type, x.value]));
  const parisNow = `${p["year"]}-${p["month"]}-${p["day"]}T${p["hour"]}:${p["minute"]}:${p["second"]}`;
  return `${session.session_date}T${session.end_time}` < parisNow;
}
