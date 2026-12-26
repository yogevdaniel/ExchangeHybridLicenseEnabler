// The Guide as data, so tests can check that every setting, state, role and reason is covered.
import { DEFAULT_SETTINGS, RANGES, type EditableKey, type NumericKey } from '../../../shared/settings.ts';
import { ROLES, STATES, type Language } from '../../../shared/types.ts';
import { dictionaries, translate, type Params } from '../i18n/core.ts';

export interface GuideEntry { id: string; title: string; lines: string[] }
export interface GuideSection { id: string; title: string; kind?: 'diagram' | 'list'; entries: GuideEntry[] }

const INTRO = ['problem', 'hurts', 'does'];
const NEVER = ['migrated', 'hold', 'content', 'checks', 'softDeleted', 'license', 'outside', 'setup'];
const START = ['choose', 'preflight', 'queue', 'watch'];
const PAGES = ['dashboard', 'users', 'rollout', 'review', 'run', 'activity', 'reports', 'settings', 'setup', 'guide'];
const PROBLEMS = ['paused', 'review', 'outside', 'runFailed', 'notRunning', 'lock', 'remediating'];
const GLOSSARY = ['hybrid', 'mailUser', 'exchangeGuid', 'baseline', 'hold', 'softDeleted', 'sku', 'circuitBreaker'];
export const FLOW = ['queue', 'preflight', 'add', 'monitor', 'outcomes'];
// The order a new Admin decides in, rather than the storage order of EDITABLE_KEYS.
const SETTINGS_ORDER: EditableKey[] = [
  'mode', 'addSchedule', 'batchSize', 'maxPerDay', 'observationHours', 'protectedIntervalHours',
  'circuitBreakerThreshold', 'remediationTimeoutHours', 'treatOrgRetentionAsHold', 'theme', 'language',
];

/** The guide entry that explains each settings field. */
export const FIELD_ANCHORS = {
  mode: 'mode',
  scheduleEnabled: 'addSchedule',
  days: 'addSchedule',
  time: 'addSchedule',
  timeZone: 'addSchedule',
  batchSize: 'batchSize',
  maxPerDay: 'maxPerDay',
  observationHours: 'observationHours',
  protectedIntervalHours: 'protectedIntervalHours',
  circuitBreakerThreshold: 'circuitBreakerThreshold',
  remediationTimeoutHours: 'remediationTimeoutHours',
  treatOrgRetentionAsHold: 'treatOrgRetentionAsHold',
  theme: 'theme',
  language: 'language',
} as const satisfies Record<string, EditableKey>;

export function guideSections(lang: Language): GuideSection[] {
  const t = (key: string, params?: Params) => translate(lang, key, params);
  const section = (id: string, entries: GuideEntry[], kind?: GuideSection['kind']): GuideSection => ({ id, title: t(`guide.sections.${id}`), kind, entries });
  const plain = (group: string, keys: string[]) => keys.map((k) => ({ id: `${group}-${k}`, title: '', lines: [t(`guide.${group}.${k}`)] }));
  const described = (prefix: string, group: string, keys: string[]) =>
    keys.map((k) => ({ id: `${prefix}-${k}`, title: t(`guide.${group}.${k}.title`), lines: [t(`guide.${group}.${k}.text`)] }));

  const weekday = new Intl.DateTimeFormat(lang === 'he' ? 'he-IL' : 'en-GB', { weekday: 'long', timeZone: 'UTC' });
  const day = (d: number) => weekday.format(new Date(Date.UTC(2026, 0, 4 + d)));
  const defaultLine = (key: EditableKey): string => {
    if (key in RANGES) {
      const [min, max] = RANGES[key as NumericKey];
      return t('guide.defaultRange', { value: String(DEFAULT_SETTINGS[key]), min, max });
    }
    const s = DEFAULT_SETTINGS;
    const values: Partial<Record<EditableKey, () => string>> = {
      mode: () => t(`modes.${s.mode}`),
      addSchedule: () => t('guide.scheduleDefault', { from: day(s.addSchedule.days[0]), to: day(s.addSchedule.days.at(-1)!), time: s.addSchedule.time }),
      treatOrgRetentionAsHold: () => t(s.treatOrgRetentionAsHold ? 'setup.on' : 'setup.off'),
      theme: () => t('header.themeSystem'),
      language: () => 'English',
    };
    return t('guide.default', { value: values[key]!() });
  };
  const setting = (key: EditableKey): GuideEntry => ({
    id: key,
    title: t(key === 'addSchedule' ? 'settings.schedule' : `settings.${key}`),
    lines: [t(`guide.settings.${key}.what`), defaultLine(key), t(`guide.settings.${key}.effect`), t(`guide.settings.${key}.advice`), t(`guide.settings.${key}.example`)],
  });
  const reasons = Object.keys((dictionaries.en as { reasons: Record<string, unknown> }).reasons);

  return [
    section('intro', plain('intro', INTRO)),
    section('how', plain('how', ['text']), 'diagram'),
    section('never', plain('never', NEVER), 'list'),
    section('start', plain('start', START), 'list'),
    section('pages', PAGES.map((p) => ({ id: `page-${p}`, title: t(`nav.${p}`), lines: [t(`guide.pages.${p}`)] }))),
    section('roles', ROLES.map((r) => ({ id: `role-${r}`, title: t(`roles.${r}`), lines: [t(`guide.roles.${r}`)] }))),
    section('states', STATES.map((s) => ({ id: `state-${s}`, title: t(`states.${s}`), lines: [t(`guide.states.${s}`)] }))),
    section('settings', [
      ...SETTINGS_ORDER.map(setting),
      { id: 'deployment', title: t('settings.deployment'), lines: [t('guide.deployment')] },
    ]),
    section('problems', [
      ...described('problem', 'problems', PROBLEMS),
      ...reasons.map((code) => ({
        id: `reason-${code}`,
        title: t(`reasons.${code}.message`, { 0: '…' }),
        lines: [t(`reasons.${code}.fix`, { 0: '…' })],
      })),
    ]),
    section('glossary', described('term', 'glossary', GLOSSARY)),
  ];
}
