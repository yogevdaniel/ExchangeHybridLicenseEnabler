import { useEffect, useState, type FormEvent } from 'react';
import { Button, MessageBar, MessageBarBody } from '@fluentui/react-components';
import { Save20Regular } from '@fluentui/react-icons';
import type { Settings } from '../../../shared/types.ts';
import { useApp, useCan, useQuery } from '../api.ts';
import { ErrorState, LoadingBlock, Ltr, PageHeader, Section } from '../components/common.tsx';
import {
  AppearanceFields, BatchFields, editable, ModeFields, MonitoringFields, ScheduleFields, useSettingsDraft,
} from '../components/SettingsFields.tsx';
import { GuideButton } from '../components/SettingGuide.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';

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
  const { t, number } = useI18n();
  const can = useCan();
  const { api } = useApp();
  const { submit } = useRequests();
  const form = useSettingsDraft(current, !can('Admin'));
  const [saving, setSaving] = useState(false);
  const [info, setInfo] = useState('');
  useEffect(() => setInfo(''), [JSON.stringify(form.draft)]);

  const { readOnly, invalid, candidate } = form;
  const dirty = JSON.stringify(editable(candidate)) !== JSON.stringify(editable(current));

  const save = async (event: FormEvent) => {
    event.preventDefault();
    if (invalid.size || readOnly) return;
    setSaving(true);
    const result = await submit('settings', () => api.put('/settings', editable(candidate)));
    if (result === 'unchanged') setInfo(t('settings.noChanges'));
    setSaving(false);
  };

  return (
    <form onSubmit={save} className="stack" noValidate>
      {readOnly && <MessageBar intent="info"><MessageBarBody>{t('settings.readOnly')}</MessageBarBody></MessageBar>}

      <Section title={t('settings.remediation')}>
        <ModeFields form={form} />
      </Section>

      <Section title={t('settings.schedule')}>
        <ScheduleFields form={form} />
      </Section>

      <Section title={t('settings.batching')}>
        <BatchFields form={form} />
      </Section>

      <Section title={t('settings.monitoring')}>
        <MonitoringFields form={form} />
      </Section>

      <Section title={t('settings.appearance')}>
        <AppearanceFields form={form} />
      </Section>

      <Section title={t('settings.deployment')}>
        <dl className="facts">
          <dt>{t('settings.group')} <GuideButton name="group" /></dt>
          <dd><bdi>{current.groupName || t('common.notAvailable')}</bdi> <Ltr className="mono muted">{current.groupId}</Ltr></dd>
          <dt>{t('settings.sku')} <GuideButton name="sku" /></dt>
          <dd><Ltr>{current.skuPartNumber || t('common.notAvailable')}</Ltr></dd>
          <dt>{t('settings.monitorInterval')} <GuideButton name="monitorInterval" /></dt><dd>{number(current.monitorIntervalMinutes)}</dd>
        </dl>
      </Section>

      {!readOnly && (
        <div className="sticky-actions">
          <span role="status" className="muted">{info}</span>
          <Button type="button" disabled={!dirty || saving} onClick={form.reset}>{t('settings.discard')}</Button>
          <Button type="submit" appearance="primary" icon={<Save20Regular />} disabled={!dirty || saving || invalid.size > 0}>{t('settings.save')}</Button>
        </div>
      )}
    </form>
  );
}
