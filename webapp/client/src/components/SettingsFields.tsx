// Settings fields shared by the Settings page and First Setup.
import { useEffect, useMemo, useState } from 'react';
import { Checkbox, Field, Input, Radio, RadioGroup, Select, Switch } from '@fluentui/react-components';
import { EDITABLE_KEYS, RANGES, validateSettings, type NumericKey } from '../../../shared/settings.ts';
import type { Settings } from '../../../shared/types.ts';
import { useI18n } from '../prefs.tsx';
import { FieldHint } from './SettingGuide.tsx';

type Draft = Omit<Settings, NumericKey> & Record<NumericKey, string>;

const NUMERIC = Object.keys(RANGES) as NumericKey[];
const toDraft = (s: Settings): Draft => ({ ...s, ...Object.fromEntries(NUMERIC.map((k) => [k, String(s[k])])) }) as unknown as Draft;
const fromDraft = (d: Draft): Settings => ({
  ...d,
  ...Object.fromEntries(NUMERIC.map((k) => [k, /^\d+$/.test(d[k].trim()) ? Number(d[k]) : NaN])),
}) as unknown as Settings;
export const editable = (s: Settings) => Object.fromEntries(EDITABLE_KEYS.map((k) => [k, s[k]]));

export function useSettingsDraft(current: Settings, readOnly: boolean, initial: Settings = current) {
  const [draft, setDraft] = useState(() => toDraft(initial));
  useEffect(() => setDraft(toDraft(initial)), [JSON.stringify(current)]);

  const candidate = fromDraft(draft);
  const invalid = new Set(validateSettings(candidate));
  if (candidate.addSchedule.enabled && !candidate.addSchedule.days.length) invalid.add('addSchedule.days');
  const timeZones = useMemo(() => {
    const zones = Intl.supportedValuesOf('timeZone');
    return zones.includes(initial.addSchedule.timeZone) ? zones : [initial.addSchedule.timeZone, ...zones];
  }, [initial.addSchedule.timeZone]);

  const set = <K extends keyof Draft>(key: K, value: Draft[K]) => setDraft((d) => ({ ...d, [key]: value }));
  const setSchedule = (changes: Partial<Settings['addSchedule']>) =>
    setDraft((d) => ({ ...d, addSchedule: { ...d.addSchedule, ...changes } }));
  const reset = () => setDraft(toDraft(current));

  return { draft, set, setSchedule, reset, candidate, invalid, timeZones, readOnly };
}

export type SettingsForm = ReturnType<typeof useSettingsDraft>;

export function ModeFields({ form }: { form: SettingsForm }) {
  const { t } = useI18n();
  return (
    <Field label={t('settings.mode')} hint={<FieldHint name="mode" />}>
      <RadioGroup value={form.draft.mode} disabled={form.readOnly} onChange={(_, d) => form.set('mode', d.value as Settings['mode'])}>
        {(['Auto', 'ApprovalRequired', 'ReportOnly'] as const).map((mode) => (
          <Radio key={mode} value={mode} label={{ children: <><strong>{t(`modes.${mode}`)}</strong><br /><span className="muted small">{t(`modeHelp.${mode}`)}</span></> }} />
        ))}
      </RadioGroup>
    </Field>
  );
}

export function ScheduleFields({ form }: { form: SettingsForm }) {
  const { t, weekday } = useI18n();
  const { draft, invalid, readOnly, setSchedule, timeZones } = form;
  const days = draft.addSchedule.days;
  return (
    <div className="stack">
      <Field hint={<FieldHint name="scheduleEnabled" />}>
        <Switch label={t('settings.scheduleEnabled')} checked={draft.addSchedule.enabled} disabled={readOnly}
          onChange={(_, d) => setSchedule({ enabled: d.checked })} />
      </Field>
      <fieldset aria-describedby={invalid.has('addSchedule.days') ? 'days-error' : 'days-help'}>
        <legend>{t('settings.days')}</legend>
        <p id="days-help" className="small muted"><FieldHint name="days" /></p>
        <div className="days">
          {[0, 1, 2, 3, 4, 5, 6].map((day) => (
            <Checkbox key={day} label={weekday(day)} disabled={readOnly} checked={days.includes(day)}
              onChange={(_, d) => setSchedule({ days: d.checked ? [...days, day].sort() : days.filter((x) => x !== day) })} />
          ))}
        </div>
        {invalid.has('addSchedule.days') && <p id="days-error" role="alert" className="small" style={{ color: 'var(--chart-4)' }}>{t('settings.selectDay')}</p>}
      </fieldset>
      <div className="form-grid">
        <Field label={t('settings.time')} hint={<FieldHint name="time" />} validationState={invalid.has('addSchedule.time') ? 'error' : 'none'}
          validationMessage={invalid.has('addSchedule.time') ? t('settings.invalidTime') : undefined}>
          <Input type="time" value={draft.addSchedule.time} readOnly={readOnly} onChange={(_, d) => setSchedule({ time: d.value })} />
        </Field>
        <Field label={t('settings.timeZone')} hint={<FieldHint name="timeZone" />} validationState={invalid.has('addSchedule.timeZone') ? 'error' : 'none'}
          validationMessage={invalid.has('addSchedule.timeZone') ? t('settings.invalidTimeZone') : undefined}>
          <Select value={draft.addSchedule.timeZone} disabled={readOnly} onChange={(_, d) => setSchedule({ timeZone: d.value })}>
            {timeZones.map((z) => <option key={z} value={z}>{z}</option>)}
          </Select>
        </Field>
      </div>
    </div>
  );
}

function NumberField({ form, name }: { form: SettingsForm; name: NumericKey }) {
  const { t, number } = useI18n();
  const [min, max] = RANGES[name];
  const invalid = form.invalid.has(name);
  return (
    <Field label={t(`settings.${name}`)} hint={<FieldHint name={name} />}
      validationState={invalid ? 'error' : 'none'}
      validationMessage={invalid ? t('settings.range', { min: number(min), max: number(max) }) : undefined}>
      <Input type="number" inputMode="numeric" min={min} max={max} step={1} value={form.draft[name]} readOnly={form.readOnly}
        onChange={(_, d) => form.set(name, d.value)} />
    </Field>
  );
}

export function BatchFields({ form }: { form: SettingsForm }) {
  return (
    <div className="form-grid">
      <NumberField form={form} name="batchSize" />
      <NumberField form={form} name="maxPerDay" />
    </div>
  );
}

export function MonitoringFields({ form }: { form: SettingsForm }) {
  const { t } = useI18n();
  return (
    <>
      <div className="form-grid">
        <NumberField form={form} name="observationHours" />
        <NumberField form={form} name="protectedIntervalHours" />
        <NumberField form={form} name="circuitBreakerThreshold" />
        <NumberField form={form} name="remediationTimeoutHours" />
      </div>
      <Field style={{ marginTop: 12 }} hint={<FieldHint name="treatOrgRetentionAsHold" />}>
        <Switch label={t('settings.treatOrgRetentionAsHold')} checked={form.draft.treatOrgRetentionAsHold} disabled={form.readOnly}
          onChange={(_, d) => form.set('treatOrgRetentionAsHold', d.checked)} />
      </Field>
    </>
  );
}

export function AppearanceFields({ form }: { form: SettingsForm }) {
  const { t } = useI18n();
  return (
    <div className="form-grid">
      <Field label={t('settings.theme')} hint={<FieldHint name="theme" />}>
        <Select value={form.draft.theme} disabled={form.readOnly} onChange={(_, d) => form.set('theme', d.value as Settings['theme'])}>
          <option value="system">{t('header.themeSystem')}</option>
          <option value="light">{t('header.themeLight')}</option>
          <option value="dark">{t('header.themeDark')}</option>
        </Select>
      </Field>
      <Field label={t('settings.language')} hint={<FieldHint name="language" />}>
        <Select value={form.draft.language} disabled={form.readOnly} onChange={(_, d) => form.set('language', d.value as Settings['language'])}>
          <option value="en">English</option>
          <option value="he">עברית</option>
        </Select>
      </Field>
    </div>
  );
}
