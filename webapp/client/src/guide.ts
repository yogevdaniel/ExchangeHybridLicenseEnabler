// What the guide contains and how it is searched (no React), shared with tests.
import type { Language } from '../../shared/types.ts';
import { ENGINE_LIMITS } from '../../shared/settings.ts';
import { dictionaries, translate } from './i18n/core.ts';

type Tree = { [key: string]: string | Tree };

const en = dictionaries.en as { guide: Record<string, Tree>; reasons: Tree };
const GUIDE = en.guide;

export const GUIDE_SECTIONS = ['overview', 'flow', 'never', 'start', 'settings', 'pages', 'roles', 'states', 'problems', 'reasons', 'glossary'] as const;
export type GuideSection = (typeof GUIDE_SECTIONS)[number];

/** Entries in the order they appear in the translations. */
export const GUIDE_ENTRIES = Object.fromEntries(
  GUIDE_SECTIONS.map((s) => [s, s === 'reasons' ? [] : Object.keys(GUIDE[s])]),
) as Record<GuideSection, string[]>;

/** Every reason code the engine can report. */
export const GUIDE_REASONS = Object.keys(en.reasons);

const TITLES: Partial<Record<GuideSection, string>> = { settings: 'settings', pages: 'nav', roles: 'roles', states: 'states', reasons: 'reasonTitles' };

const leaves = (node: string | Tree): string[] => (typeof node === 'string' ? [node] : Object.values(node).flatMap(leaves));

/** The matching "section.entry" ids, or null when there is nothing to search for. */
export function searchGuide(lang: Language, query: string): Set<string> | null {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length) return null;
  const dictionary = dictionaries[lang] as { guide: Record<string, Tree>; reasons: Tree };
  const found = new Set<string>();
  for (const section of GUIDE_SECTIONS) {
    for (const id of section === 'reasons' ? GUIDE_REASONS : GUIDE_ENTRIES[section]) {
      const body = section === 'reasons' ? dictionary.reasons[id] : dictionary.guide[section][id];
      const title = TITLES[section] ? translate(lang, `${TITLES[section]}.${id}`) : '';
      const text = [title, ...leaves(body)].join(' ').replace(/\{(\w+)\}/g, (_, k: keyof typeof ENGINE_LIMITS) => String(ENGINE_LIMITS[k] ?? '')).toLowerCase();
      if (words.every((w) => text.includes(w))) found.add(`${section}.${id}`);
    }
  }
  return found;
}
