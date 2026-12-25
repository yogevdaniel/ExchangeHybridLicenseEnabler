import type { Settings } from './types.ts';

// Mirrors Get-ExLicDefaultSettings and Test-ExLicSettings in the engine.
export const DEFAULT_SETTINGS: Settings = {
  mode: 'ApprovalRequired',
  groupId: '',
  groupName: '',
  skuId: '',
  skuPartNumber: '',
  batchSize: 10,
  maxPerDay: 50,
  addSchedule: { enabled: true, days: [0, 1, 2, 3, 4], time: '09:00', timeZone: 'UTC' },
  monitorIntervalMinutes: 30,
  protectedIntervalHours: 6,
  observationHours: 72,
  circuitBreakerThreshold: 3,
  treatOrgRetentionAsHold: true,
  remediationTimeoutHours: 48,
  theme: 'system',
  language: 'en',
  setupCompletedUtc: '',
  setupCompletedBy: '',
  setupPrefilled: [],
};

export const RANGES = {
  batchSize: [1, 1000],
  maxPerDay: [1, 10000],
  observationHours: [1, 720],
  protectedIntervalHours: [1, 168],
  circuitBreakerThreshold: [0, 1000],
  remediationTimeoutHours: [1, 720],
} as const;

/** Fixed limits of the engine, shown in the guide. A test compares them with the engine. */
export const ENGINE_LIMITS = { breakerWindowHours: 24, deletionsPerRun: 5, deletionsPerDay: 20, approvalHours: 24 } as const;

export type NumericKey = keyof typeof RANGES;

export const EDITABLE_KEYS = [
  'mode', 'batchSize', 'maxPerDay', 'addSchedule', 'protectedIntervalHours', 'observationHours',
  'circuitBreakerThreshold', 'treatOrgRetentionAsHold', 'remediationTimeoutHours', 'theme', 'language',
] as const;
export type EditableKey = (typeof EDITABLE_KEYS)[number];

export function isTimeZone(value: unknown): boolean {
  if (typeof value !== 'string' || !value || value.length > 64) return false;
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: value });
    return true;
  } catch {
    return false;
  }
}

/** Returns the names of invalid settings. */
export function validateSettings(s: Settings): string[] {
  const errors: string[] = [];
  if (!['Auto', 'ApprovalRequired', 'ReportOnly'].includes(s.mode)) errors.push('mode');
  for (const [key, [min, max]] of Object.entries(RANGES) as [NumericKey, readonly [number, number]][]) {
    const v = s[key];
    if (!Number.isInteger(v) || v < min || v > max) errors.push(key);
  }
  const sched = s.addSchedule;
  if (!sched || typeof sched !== 'object') errors.push('addSchedule');
  else {
    if (typeof sched.enabled !== 'boolean') errors.push('addSchedule.enabled');
    if (typeof sched.time !== 'string' || !/^([01]\d|2[0-3]):[0-5]\d$/.test(sched.time)) errors.push('addSchedule.time');
    if (!Array.isArray(sched.days) || sched.days.some((d) => !Number.isInteger(d) || d < 0 || d > 6)
      || new Set(sched.days).size !== sched.days.length) errors.push('addSchedule.days');
    if (!isTimeZone(sched.timeZone)) errors.push('addSchedule.timeZone');
  }
  if (typeof s.treatOrgRetentionAsHold !== 'boolean') errors.push('treatOrgRetentionAsHold');
  if (!['system', 'light', 'dark'].includes(s.theme)) errors.push('theme');
  if (!['en', 'he'].includes(s.language)) errors.push('language');
  return errors;
}
