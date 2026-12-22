/**
 * Clip dates are the owner's local dates in the configured time zone (America/Chicago unless the config's
 * `timeZone` says otherwise), so they are right whatever time zone the Relay's machine or container runs in.
 */
export const DEFAULT_TIME_ZONE = "America/Chicago";

export function validTimeZone(zone: unknown): zone is string {
  if (typeof zone !== "string" || !zone) return false;
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: zone });
    return true;
  } catch {
    return false;
  }
}

const formatters = new Map<string, Intl.DateTimeFormat>();
function parts(date: Date, zone: string): Record<string, string> {
  let format = formatters.get(zone);
  if (!format) {
    format = new Intl.DateTimeFormat("en-US", {
      timeZone: zone, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", second: "2-digit", timeZoneName: "longOffset",
    });
    formatters.set(zone, format);
  }
  return Object.fromEntries(format.formatToParts(date).map((p) => [p.type, p.value]));
}

/** YYYY-MM-DD in the zone. */
export function dayOf(date: Date, zone: string): string {
  const p = parts(date, zone);
  return `${p.year}-${p.month}-${p.day}`;
}

/** The local date of an ISO 8601 timestamp, in the zone. */
export function localDay(iso: string, zone: string): string {
  return dayOf(new Date(iso), zone);
}

/** A local time in the zone with its offset: 2026-11-24T15:31:05-06:00. */
export function localTimestamp(date: Date, zone: string): string {
  const p = parts(date, zone);
  const offset = p.timeZoneName === "GMT" ? "+00:00" : p.timeZoneName.replace(/^GMT/, "");
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:${p.second}${offset}`;
}

/** A YYYY-MM-DD date moved by whole days. */
export function addDays(day: string, days: number): string {
  const date = new Date(`${day}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/** ISO 8601 with a time and an offset (Z counts), as the apps send saved_at. */
export function isOffsetTimestamp(value: unknown): value is string {
  return typeof value === "string" &&
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,9})?)?(Z|[+-]\d{2}:\d{2})$/.test(value) &&
    !Number.isNaN(Date.parse(value));
}
