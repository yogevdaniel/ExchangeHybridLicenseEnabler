import { ID_LIMIT } from '../../shared/types.ts';
import { HttpError } from './security.ts';

export const GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const REQUEST_ID = /^\d{17}-[0-9a-f]{8}$/;

const bad = (code: string, message: string) => new HttpError(400, code, message);

export function guid(value: unknown, name = 'id'): string {
  if (typeof value !== 'string' || !GUID.test(value)) throw bad('invalidInput', `${name} must be a GUID`);
  return value.toLowerCase();
}

export function ids(value: unknown): string[] {
  if (!Array.isArray(value) || !value.length) throw bad('invalidInput', 'ids must be a non-empty array');
  if (value.length > ID_LIMIT) throw bad('tooMany', `At most ${ID_LIMIT} ids per request`);
  return [...new Set(value.map((v) => guid(v, 'ids')))];
}

export function upns(value: unknown): string[] {
  if (!Array.isArray(value) || !value.length) throw bad('invalidInput', 'upns must be a non-empty array');
  if (value.length > ID_LIMIT) throw bad('tooMany', `At most ${ID_LIMIT} users per request`);
  const result = new Map<string, string>();
  for (const v of value) {
    if (typeof v !== 'string') throw bad('invalidInput', 'upns must be strings');
    const upn = v.trim();
    if (!upn || upn.length > 320 || /[\u0000-\u001f]/.test(upn)) throw bad('invalidInput', 'Invalid user principal name');
    result.set(upn.toLowerCase(), upn);
  }
  return [...result.values()];
}

export function text(value: unknown, name: string, max: number, min = 0): string {
  if (value === undefined && min === 0) return '';
  if (typeof value !== 'string' || value.length > max || value.trim().length < min) {
    throw bad('invalidInput', `${name} must be a string of ${min}-${max} characters`);
  }
  return value;
}

/** Query string values: a single string, or undefined. */
export function query(value: unknown, max = 200): string {
  return typeof value === 'string' ? value.slice(0, max) : '';
}

export function oneOf<T extends string>(value: unknown, allowed: readonly T[], name: string): T {
  if (typeof value !== 'string' || !allowed.includes(value as T)) throw bad('invalidInput', `Invalid ${name}`);
  return value as T;
}

export function wholeNumber(value: unknown, name: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) throw bad('invalidInput', `${name} must be a whole number`);
  return value;
}

export function intInRange(value: unknown, fallback: number, min: number, max: number): number {
  const n = Number.parseInt(query(value), 10);
  return Number.isNaN(n) ? fallback : Math.min(max, Math.max(min, n));
}
