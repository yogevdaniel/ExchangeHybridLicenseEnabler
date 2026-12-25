import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { dictionaries, reasonText, translate } from '../client/src/i18n/core.ts';
import { GUIDE_ENTRIES, GUIDE_REASONS, GUIDE_SECTIONS, searchGuide } from '../client/src/guide.ts';
import { extractUpns, toCsv } from '../client/src/utils/csv.ts';
import { DEFAULT_SETTINGS, EDITABLE_KEYS, ENGINE_LIMITS } from '../shared/settings.ts';
import { ROLES, STATES } from '../shared/types.ts';

describe('CSV', () => {
  it('reads the upn column or a plain list, deduplicating and reporting invalid lines', () => {
    expect(extractUpns('\uFEFFname;upn\r\n"Doe; J";user1@contoso.com\r\nx;USER1@contoso.com\r\ny;nope\r\n'))
      .toEqual({ upns: ['USER1@contoso.com'], invalid: ['nope'] });
    expect(extractUpns('user1@contoso.com\n\nuser2@contoso.com\n').upns).toEqual(['user1@contoso.com', 'user2@contoso.com']);
  });

  it('adds a BOM and neutralizes spreadsheet formulas', () => {
    const csv = toCsv(['a', 'b'], [['=HYPERLINK("x")', '@cmd'], ['-1+2', -5]]);
    expect(csv.startsWith('\uFEFF')).toBe(true);
    expect(csv).toContain(`"'=HYPERLINK(""x"")","'@cmd"`);
    expect(csv).toContain(`"'-1+2","-5"`);
  });
});

describe('translations', () => {
  const keys = (node: unknown, prefix = ''): string[] => typeof node === 'string' ? [prefix]
    : Object.entries(node as object).flatMap(([k, v]) => keys(v, prefix ? `${prefix}.${k}` : k));
  const placeholders = (value: string) => (value.match(/\{\w+\}/g) ?? []).sort().join();
  const read = (node: unknown, key: string) => key.split('.').reduce((n, k) => (n as Record<string, unknown>)[k], node) as string;

  it('has the same keys and placeholders in English and Hebrew', () => {
    expect(keys(dictionaries.he).sort()).toEqual(keys(dictionaries.en).sort());
    for (const key of keys(dictionaries.en)) {
      expect(placeholders(read(dictionaries.he, key)), key).toBe(placeholders(read(dictionaries.en, key)));
    }
  });

  it('defines every literal key the client uses', () => {
    const source = new URL('../client/src/', import.meta.url);
    const used = readdirSync(source, { recursive: true, encoding: 'utf8' })
      .filter((file) => file.endsWith('.tsx'))
      .flatMap((file) => [...readFileSync(new URL(file.replaceAll('\\', '/'), source), 'utf8').matchAll(/\bt\('([\w.]+)'/g)].map((m) => m[1]));
    expect(used.length).toBeGreaterThan(100);
    expect([...new Set(used)].filter((key) => translate('en', key) === key)).toEqual([]);
  });

  it('translates reason codes with arguments and falls back to engine text', () => {
    expect(reasonText('en', { code: 'NoSeat', args: ['SPE_E5'] }).message).toBe('No license seat is available for SPE_E5.');
    expect(reasonText('he', { code: 'NoSeat', args: ['SPE_E5'] }).message).toContain('SPE_E5');
    expect(reasonText('he', { code: 'Future', args: [], message: 'Engine text', fix: 'Fix it' })).toEqual({ message: 'Engine text', fix: 'Fix it' });
  });
});

describe('guide', () => {
  const engine = readFileSync(new URL('../../runbooks/ExLic.Engine.psm1', import.meta.url), 'utf8');

  it('explains every setting an Admin can change, every role, state and page', () => {
    const settings = EDITABLE_KEYS.flatMap((k) => (k === 'addSchedule'
      ? Object.keys(DEFAULT_SETTINGS.addSchedule).map((s) => (s === 'enabled' ? 'scheduleEnabled' : s)) : [k]));
    expect(GUIDE_ENTRIES.settings).toEqual(expect.arrayContaining(settings));
    for (const key of GUIDE_ENTRIES.settings) {
      for (const lang of ['en', 'he'] as const) {
        expect(translate(lang, `guide.settings.${key}.what`), key).not.toBe(`guide.settings.${key}.what`);
        expect(translate(lang, `guide.settings.${key}.advice`), key).not.toBe(`guide.settings.${key}.advice`);
        expect(translate(lang, `settings.${key}`), key).not.toBe(`settings.${key}`);
      }
    }
    expect(GUIDE_ENTRIES.roles.sort()).toEqual([...ROLES].sort());
    expect(GUIDE_ENTRIES.states.sort()).toEqual([...STATES].sort());
    const layout = readFileSync(new URL('../client/src/components/Layout.tsx', import.meta.url), 'utf8');
    expect(GUIDE_ENTRIES.pages.sort()).toEqual([...layout.matchAll(/\{ path: '[^']*', key: '(\w+)'/g)].map((m) => m[1]).sort());
  });

  it('has a title and a fix for every reason the engine can give', () => {
    const table = /\$script:ReasonText = @\{([\s\S]*?)\n\}/.exec(engine)![1];
    const codes = [...table.matchAll(/^\s+(\w+)\s+= @\(/gm)].map((m) => m[1]);
    expect(codes.length).toBeGreaterThan(20);
    expect([...GUIDE_REASONS].sort()).toEqual(codes.sort());
    for (const code of codes) expect(translate('en', `reasonTitles.${code}`), code).not.toBe(`reasonTitles.${code}`);
  });

  it('states the limits the engine really applies', () => {
    const constant = (name: string) => Number(new RegExp(`\\$script:${name} = (\\d+)`).exec(engine)?.[1]);
    expect(ENGINE_LIMITS).toEqual({
      breakerWindowHours: constant('BreakerWindowHours'), deletionsPerRun: constant('MaxDeletionsPerRun'),
      deletionsPerDay: constant('MaxDeletionsPerDay'), approvalHours: constant('ApprovalLifetimeHours'),
    });
  });

  it('finds entries in both languages by title and by text', () => {
    expect(searchGuide('en', ' ')).toBeNull();
    expect(searchGuide('en', 'batch size')).toContain('settings.batchSize');
    expect(searchGuide('he', 'גודל אצווה')).toContain('settings.batchSize');
    expect(searchGuide('en', 'exchangeguid empty')).toContain('reasons.NoExchangeGuid');
    expect(searchGuide('en', 'zzzz')!.size).toBe(0);
    expect(GUIDE_SECTIONS.every((s) => s === 'reasons' || GUIDE_ENTRIES[s].length > 0)).toBe(true);
  });
});
