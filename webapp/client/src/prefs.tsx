// Theme and language preferences. Stored choices win over the tenant defaults from settings.
import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import type { Language, ThemePref } from '../../shared/types.ts';
import { reasonText, translate, type Params } from './i18n/core.ts';

const THEME_KEY = 'exlic.theme';
const LANG_KEY = 'exlic.lang';
const THEMES: ThemePref[] = ['system', 'light', 'dark'];
const LANGS: Language[] = ['en', 'he'];

function readStored<T extends string>(key: string, allowed: T[]): T | null {
  const fromUrl = new URLSearchParams(window.location.search).get(key.split('.')[1]) as T | null;
  if (fromUrl && allowed.includes(fromUrl)) {
    write(key, fromUrl);
    return fromUrl;
  }
  try {
    const value = window.localStorage.getItem(key) as T | null;
    return value && allowed.includes(value) ? value : null;
  } catch {
    return null;
  }
}

function write(key: string, value: string) {
  try {
    window.localStorage.setItem(key, value);
  } catch {
    // Private mode or blocked storage: the preference lasts for this page only.
  }
}

export function useMediaQuery(query: string): boolean {
  const [matches, setMatches] = useState(() => window.matchMedia(query).matches);
  useEffect(() => {
    const media = window.matchMedia(query);
    const update = () => setMatches(media.matches);
    update();
    media.addEventListener('change', update);
    return () => media.removeEventListener('change', update);
  }, [query]);
  return matches;
}

interface Prefs {
  theme: ThemePref;
  dark: boolean;
  lang: Language;
  setTheme: (t: ThemePref) => void;
  setLang: (l: Language) => void;
  applyDefaults: (theme: ThemePref, lang: Language) => void;
}

const PrefsContext = createContext<Prefs | null>(null);

export function PrefsProvider({ children }: { children: ReactNode }) {
  const [theme, setThemeState] = useState<ThemePref>(() => readStored(THEME_KEY, THEMES) ?? 'system');
  const [lang, setLangState] = useState<Language>(() => readStored(LANG_KEY, LANGS) ?? 'en');
  const systemDark = useMediaQuery('(prefers-color-scheme: dark)');
  const dark = theme === 'dark' || (theme === 'system' && systemDark);

  const setTheme = useCallback((value: ThemePref) => { write(THEME_KEY, value); setThemeState(value); }, []);
  const setLang = useCallback((value: Language) => { write(LANG_KEY, value); setLangState(value); }, []);
  const applyDefaults = useCallback((t: ThemePref, l: Language) => {
    if (!readStored(THEME_KEY, THEMES) && THEMES.includes(t)) setThemeState(t);
    if (!readStored(LANG_KEY, LANGS) && LANGS.includes(l)) setLangState(l);
  }, []);

  useEffect(() => {
    const root = document.documentElement;
    root.lang = lang;
    root.dir = lang === 'he' ? 'rtl' : 'ltr';
    root.dataset.theme = dark ? 'dark' : 'light';
    root.style.colorScheme = dark ? 'dark' : 'light';
  }, [lang, dark]);

  const value = useMemo(() => ({ theme, dark, lang, setTheme, setLang, applyDefaults }),
    [theme, dark, lang, setTheme, setLang, applyDefaults]);
  return <PrefsContext value={value}>{children}</PrefsContext>;
}

export function usePrefs(): Prefs {
  return useContext(PrefsContext)!;
}

export function useI18n() {
  const { lang } = usePrefs();
  return useMemo(() => {
    const locale = lang === 'he' ? 'he-IL' : 'en-GB';
    const dateTime = new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeStyle: 'short' });
    const dateOnly = new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeZone: 'UTC' });
    const shortDate = new Intl.DateTimeFormat(locale, { day: 'numeric', month: 'short', timeZone: 'UTC' });
    const weekday = new Intl.DateTimeFormat(locale, { weekday: 'short', timeZone: 'UTC' });
    const numberFormat = new Intl.NumberFormat(locale);
    const percent = new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 0 });
    const valid = (iso?: string) => (iso && !Number.isNaN(Date.parse(iso)) ? new Date(iso) : null);
    const t = (key: string, params?: Params, fallback?: string) => translate(lang, key, params, fallback);
    return {
      lang,
      locale,
      rtl: lang === 'he',
      t,
      reason: (r: Parameters<typeof reasonText>[1]) => reasonText(lang, r),
      dateTime: (iso?: string) => (valid(iso) ? dateTime.format(valid(iso)!) : t('common.notAvailable')),
      date: (iso?: string) => (valid(iso) ? dateOnly.format(valid(iso)!) : t('common.notAvailable')),
      shortDate: (iso: string) => (valid(iso) ? shortDate.format(valid(iso)!) : iso),
      /** 0 = Sunday, as in the engine. */
      weekday: (day: number) => weekday.format(new Date(Date.UTC(2026, 0, 4 + day))),
      number: (n: number) => numberFormat.format(n),
      percent: (n: number) => percent.format(n),
    };
  }, [lang]);
}
