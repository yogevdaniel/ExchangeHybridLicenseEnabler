import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { dictionaries, reasonText, translate } from '../client/src/i18n/core.ts';
import { extractUpns, toCsv } from '../client/src/utils/csv.ts';
import { FIELD_ANCHORS, guideSections } from '../client/src/guide/content.ts';
import { EDITABLE_KEYS } from '../shared/settings.ts';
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

describe('guide', () => {
  const engine = readFileSync(new URL('../../runbooks/ExLic.Engine.psm1', import.meta.url), 'utf8');
  const reasonBlock = engine.slice(engine.indexOf('$script:ReasonText = @{'));
  const reasonCodes = [...reasonBlock.slice(0, reasonBlock.indexOf('\n}')).matchAll(/^\s+(\w+)\s*=/gm)].map((m) => m[1]);

  it('covers every setting, state, role and engine reason in both languages, with unique anchors', () => {
    expect(reasonCodes.length).toBeGreaterThan(20);
    for (const lang of ['en', 'he'] as const) {
      const entries = guideSections(lang).flatMap((s) => s.entries);
      const ids = entries.map((e) => e.id);
      expect(new Set(ids).size).toBe(ids.length);
      for (const id of [...EDITABLE_KEYS, ...STATES.map((s) => `state-${s}`), ...ROLES.map((r) => `role-${r}`), ...reasonCodes.map((c) => `reason-${c}`)]) {
        expect(ids, `${lang} ${id}`).toContain(id);
      }
      const text = entries.flatMap((e) => [e.title, ...e.lines]).join('\n');
      expect(text).not.toMatch(/(guide|reasons|states|roles|settings|nav)\.\w/);
      for (const code of reasonCodes) expect(translate(lang, `reasons.${code}.message`), code).not.toBe(`reasons.${code}.message`);
    }
  });

  it('has an entry for every field link', () => {
    const ids = guideSections('en').flatMap((s) => s.entries.map((e) => e.id));
    for (const anchor of Object.values(FIELD_ANCHORS)) expect(ids).toContain(anchor);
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
