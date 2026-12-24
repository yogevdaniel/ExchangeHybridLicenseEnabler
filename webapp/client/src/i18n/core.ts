// Pure translation helpers (no React), shared with tests.
import type { Language, Reason } from '../../../shared/types.ts';
import en from './en.json';
import he from './he.json';

export const dictionaries: Record<Language, unknown> = { en, he };

export type Params = Record<string, string | number>;

function lookup(dictionary: unknown, key: string): string | undefined {
  let node = dictionary;
  for (const part of key.split('.')) node = (node as Record<string, unknown> | undefined)?.[part];
  return typeof node === 'string' ? node : undefined;
}

// Isolate inserted values (UPNs, GUIDs) so they render correctly inside right-to-left text.
const isolate = (lang: Language, value: string) => (lang === 'he' ? `\u2068${value}\u2069` : value);

export function translate(lang: Language, key: string, params?: Params, fallback?: string): string {
  const template = lookup(dictionaries[lang], key) ?? lookup(dictionaries.en, key) ?? fallback ?? key;
  if (!params) return template;
  return template.replace(/\{(\w+)\}/g, (match, name: string) =>
    name in params ? isolate(lang, String(params[name])) : match);
}

export function reasonText(lang: Language, reason: Reason): { message: string; fix: string } {
  const params = Object.fromEntries(reason.args.map((a, i) => [String(i), a]));
  return {
    message: translate(lang, `reasons.${reason.code}.message`, params, reason.message || reason.code),
    fix: translate(lang, `reasons.${reason.code}.fix`, params, reason.fix ?? ''),
  };
}
