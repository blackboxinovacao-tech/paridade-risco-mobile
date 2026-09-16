export const DEFAULT_PLUGGY_FALLBACK_INTERVAL_MINUTES = 8;

export function isPluggyFallbackDue(input: {
  lastSyncAt: Date | null;
  lastSyncStatus: string | null;
  now?: Date;
  intervalMinutes?: number;
}): boolean {
  if (input.lastSyncStatus !== "SUCCEEDED" || !input.lastSyncAt) return true;
  const intervalMinutes = input.intervalMinutes ?? DEFAULT_PLUGGY_FALLBACK_INTERVAL_MINUTES;
  if (!input.now) return true;

  // Cron has minute precision, while lastSyncAt records the seconds spent syncing.
  // Compare minute buckets so a run finishing a few seconds after the previous
  // trigger does not make the next trigger skip and double the effective cadence.
  const minuteMs = 60_000;
  const currentMinute = Math.floor(input.now.getTime() / minuteMs);
  const lastSyncMinute = Math.floor(input.lastSyncAt.getTime() / minuteMs);
  return currentMinute - lastSyncMinute >= intervalMinutes;
}
