import { useEffect, useMemo, useState, type FormEvent } from 'react';
import { Button, Checkbox, Field, Input, MessageBar, MessageBarBody, Radio, RadioGroup, Select, Switch } from '@fluentui/react-components';
import { Save20Regular } from '@fluentui/react-icons';
import { EDITABLE_KEYS, RANGES, validateSettings, type NumericKey } from '../../../shared/settings.ts';
import type { Settings } from '../../../shared/types.ts';
import { useApp, useCan, useQuery } from '../api.ts';
import { ErrorState, LoadingBlock, Ltr, PageHeader, Section } from '../components/common.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';

type Draft = Omit<Settings, NumericKey> & Record<NumericKey, string>;

const NUMERIC = Object.keys(RANGES) as NumericKey[];
const toDraft = (s: Settings): Draft => ({ ...s, ...Object.fromEntries(NUMERIC.map((k) => [k, String(s[k])])) }) as unknown as Draft;
const fromDraft = (d: Draft): Settings => ({
  ...d,
  ...Object.fromEntries(NUMERIC.map((k) => [k, /^\d+$/.test(d[k].trim()) ? Number(d[k]) : NaN])),
}) as unknown as Settings;
const editable = (s: Settings) => Object.fromEntries(EDITABLE_KEYS.map((k) => [k, s[k]]));

export default function SettingsPage() {
  const { data, error, reload } = useQuery<Settings>('/settings');
  const { t } = useI18n();
  return (
    <>
      <PageHeader title={t('settings.title')} subtitle={t('settings.subtitle')} onRefresh={reload} />
      {error && <ErrorState error={error} onRetry={reload} />}
      {!data ? !error && <Section><LoadingBlock rows={10} /></Section> : <Form current={data} />}
    </>
  );
}

function Form({ current }: { current: Settings }) {
  const { t, weekday, number } = useI18n();
  const can = useCan();
  const { api } = useApp();
  const { submit } = useRequests();
  const [draft, setDraft] = useState(() => toDraft(current));
  const [saving, setSaving] = useState(false);
  const [info, setInfo] = useState('');
  useEffect(() => setDraft(toDraft(current)), [JSON.stringify(current)]);

  const readOnly = !can('Admin');
  const candidate = fromDraft(draft);
  const invalid = new Set(validateSettings(candidate));
  if (candidate.addSchedule.enabled && !candidate.addSchedule.days.length) invalid.add('addSchedule.days');
  const dirty = JSON.stringify(editable(candidate)) !== JSON.stringify(editable(current));
  const timeZones = useMemo(() => {
    const zones = Intl.supportedValuesOf('timeZone');
    return zones.includes(current.addSchedule.timeZone) ? zones : [current.addSchedule.timeZone, ...zones];
  }, [current.addSchedule.timeZone]);

  const set = <K extends keyof Draft>(key: K, value: Draft[K]) => { setDraft((d) => ({ ...d, [key]: value })); setInfo(''); };
  const setSchedule = (changes: Partial<Settings['addSchedule']>) => set('addSchedule', { ...draft.addSchedule, ...changes });

  const save = async (event: FormEvent) => {
    event.preventDefault();
    if (invalid.size || readOnly) return;
    setSaving(true);
    const result = await submit('settings', () => api.put('/settings', editable(candidate)));
    if (result === 'unchanged') setInfo(t('settings.noChanges'));
    setSaving(false);
  };

  const numberField = (key: NumericKey, hint?: string) => {
    const [min, max] = RANGES[key];
    return (
      <Field label={t(`settings.${key}`)} hint={hint}
        validationState={invalid.has(key) ? 'error' : 'none'}
        validationMessage={invalid.has(key) ? t('settings.range', { min: number(min), max: number(max) }) : undefined}>
        <Input type="number" inputMode="numeric" min={min} max={max} step={1} value={draft[key]} readOnly={readOnly}
          onChange={(_, d) => set(key, d.value)} />
      </Field>
    );
  };

  return (
    <form onSubmit={save} className="stack" noValidate>
      {readOnly && <MessageBar intent="info"><MessageBarBody>{t('settings.readOnly')}</MessageBarBody></MessageBar>}

      <Section title={t('settings.remediation')}>
        <Field label={t('settings.mode')}>
          <RadioGroup value={draft.mode} disabled={readOnly} onChange={(_, d) => set('mode', d.value as Settings['mode'])}>
            {(['Auto', 'ApprovalRequired', 'ReportOnly'] as const).map((mode) => (
              <Radio key={mode} value={mode} label={{ children: <><strong>{t(`modes.${mode}`)}</strong><br /><span className="muted small">{t(`modeHelp.${mode}`)}</span></> }} />
            ))}
          </RadioGroup>
        </Field>
      </Section>

      <Section title={t('settings.schedule')}>
        <div className="stack">
          <Switch label={t('settings.scheduleEnabled')} checked={draft.addSchedule.enabled} disabled={readOnly}
            onChange={(_, d) => setSchedule({ enabled: d.checked })} />
          <fieldset aria-describedby={invalid.has('addSchedule.days') ? 'days-error' : undefined}>
            <legend>{t('settings.days')}</legend>
            <div className="days">
              {[0, 1, 2, 3, 4, 5, 6].map((day) => (
                <Checkbox key={day} label={weekday(day)} disabled={readOnly} checked={draft.addSchedule.days.includes(day)}
                  onChange={(_, d) => setSchedule({ days: d.checked ? [...draft.addSchedule.days, day].sort() : draft.addSchedule.days.filter((x) => x !== day) })} />
              ))}
            </div>
            {invalid.has('addSchedule.days') && <p id="days-error" role="alert" className="small" style={{ color: 'var(--chart-4)' }}>{t('settings.selectDay')}</p>}
          </fieldset>
          <div className="form-grid">
            <Field label={t('settings.time')} validationState={invalid.has('addSchedule.time') ? 'error' : 'none'}
              validationMessage={invalid.has('addSchedule.time') ? t('settings.invalidTime') : undefined}>
              <Input type="time" value={draft.addSchedule.time} readOnly={readOnly} onChange={(_, d) => setSchedule({ time: d.value })} />
            </Field>
            <Field label={t('settings.timeZone')} validationState={invalid.has('addSchedule.timeZone') ? 'error' : 'none'}
              validationMessage={invalid.has('addSchedule.timeZone') ? t('settings.invalidTimeZone') : undefined}>
              <Select value={draft.addSchedule.timeZone} disabled={readOnly} onChange={(_, d) => setSchedule({ timeZone: d.value })}>
                {timeZones.map((z) => <option key={z} value={z}>{z}</option>)}
              </Select>
            </Field>
          </div>
        </div>
      </Section>

      <Section title={t('settings.batching')}>
        <div className="form-grid">
          {numberField('batchSize')}
          {numberField('maxPerDay')}
        </div>
      </Section>

      <Section title={t('settings.monitoring')}>
        <div className="form-grid">
          {numberField('observationHours', t('settings.observationHint'))}
          {numberField('protectedIntervalHours')}
          {numberField('circuitBreakerThreshold', t('settings.circuitBreakerHint'))}
          {numberField('remediationTimeoutHours')}
        </div>
        <Switch style={{ marginTop: 12 }} label={t('settings.treatOrgRetentionAsHold')} checked={draft.treatOrgRetentionAsHold} disabled={readOnly}
          onChange={(_, d) => set('treatOrgRetentionAsHold', d.checked)} />
      </Section>

      <Section title={t('settings.appearance')}>
        <div className="form-grid">
          <Field label={t('settings.theme')}>
            <Select value={draft.theme} disabled={readOnly} onChange={(_, d) => set('theme', d.value as Settings['theme'])}>
              <option value="system">{t('header.themeSystem')}</option>
              <option value="light">{t('header.themeLight')}</option>
              <option value="dark">{t('header.themeDark')}</option>
            </Select>
          </Field>
          <Field label={t('settings.language')}>
            <Select value={draft.language} disabled={readOnly} onChange={(_, d) => set('language', d.value as Settings['language'])}>
              <option value="en">English</option>
              <option value="he">עברית</option>
            </Select>
          </Field>
        </div>
      </Section>

      <Section title={t('settings.deployment')}>
        <dl className="facts">
          <dt>{t('settings.group')}</dt>
          <dd><bdi>{current.groupName || t('common.notAvailable')}</bdi> <Ltr className="mono muted">{current.groupId}</Ltr></dd>
          <dt>{t('settings.sku')}</dt>
          <dd><Ltr>{current.skuPartNumber || t('common.notAvailable')}</Ltr></dd>
          <dt>{t('settings.monitorInterval')}</dt><dd>{number(current.monitorIntervalMinutes)}</dd>
        </dl>
      </Section>

      {!readOnly && (
        <div className="sticky-actions">
          <span role="status" className="muted">{info}</span>
          <Button type="button" disabled={!dirty || saving} onClick={() => setDraft(toDraft(current))}>{t('settings.discard')}</Button>
          <Button type="submit" appearance="primary" icon={<Save20Regular />} disabled={!dirty || saving || invalid.size > 0}>{t('settings.save')}</Button>
        </div>
      )}
    </form>
  );
}
