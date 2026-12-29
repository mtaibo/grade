// The snapshot's dates are instants; people and AIs talk in the user's local time.

const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;

export function resolveTimeZone(raw?: string | null): string {
  if (raw) {
    try {
      Intl.DateTimeFormat("en-CA", { timeZone: raw });
      return raw;
    } catch {
      // Not a time zone this runtime knows.
    }
  }
  return "UTC";
}

function localParts(date: Date, timeZone: string): Record<string, string> {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    hourCycle: "h23",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(date);
  return Object.fromEntries(parts.map((p) => [p.type, p.value]));
}

export function localDayString(date: Date, timeZone: string): string {
  const p = localParts(date, timeZone);
  return `${p.year}-${p.month}-${p.day}`;
}

/** "2027-01-14T10:00", as the user's clock shows it. */
export function localMinuteString(date: Date, timeZone: string): string {
  const p = localParts(date, timeZone);
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}`;
}

function offsetMinutes(date: Date, timeZone: string): number {
  const p = localParts(date, timeZone);
  const asUTC = Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second);
  return Math.round((asUTC - Math.floor(date.getTime() / 1000) * 1000) / 60_000);
}

/** An instant as local time with its offset ("2027-01-14T10:00+01:00"); what isn't a date stays. */
export function localISO(raw: string | null | undefined, timeZone: string): string | undefined {
  if (!raw) return undefined;
  const ts = Date.parse(raw);
  if (Number.isNaN(ts)) return raw;
  const date = new Date(ts);
  const offset = offsetMinutes(date, timeZone);
  const abs = Math.abs(offset);
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${localMinuteString(date, timeZone)}${offset < 0 ? "-" : "+"}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`;
}

/** The instant of a local "YYYY-MM-DDTHH:MM"; a day alone is 9:00, as in the app. */
export function instantOfLocal(text: string, timeZone: string): Date {
  const [day, clock = "09:00"] = text.split("T");
  const [y, m, d] = day.split("-").map(Number);
  const [h, min] = clock.split(":").map(Number);
  const wall = Date.UTC(y, m - 1, d, h, min);
  // Twice, so an hour near a clock change takes the offset it ends up with.
  let instant = wall - offsetMinutes(new Date(wall), timeZone) * 60_000;
  instant = wall - offsetMinutes(new Date(instant), timeZone) * 60_000;
  return new Date(instant);
}

/** The local day of a snapshot date, which can also be a bare day. */
export function isoDayOfSnapshotDate(raw: string | null | undefined, timeZone: string): string | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (ISO_DAY.test(trimmed)) return trimmed;
  const ts = Date.parse(trimmed);
  return Number.isNaN(ts) ? null : localDayString(new Date(ts), timeZone);
}
