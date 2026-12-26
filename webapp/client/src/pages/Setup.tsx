// First Setup: an Admin confirms the operational settings before anything is added or deleted.
import { useEffect, useState } from 'react';
import { Button, MessageBar, MessageBarBody, Spinner, ToggleButton } from '@fluentui/react-components';
import { Checkmark16Regular } from '@fluentui/react-icons';
import type { RequestView, Settings, Submitted } from '../../../shared/types.ts';
import { useApp, useQuery } from '../api.ts';
import { ErrorState, LoadingBlock, PageHeader, Section } from '../components/common.tsx';
import {
  AppearanceFields, BatchFields, editable, ModeFields, MonitoringFields, ScheduleFields, useSettingsDraft,
} from '../components/SettingsFields.tsx';
import { useI18n, usePrefs } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';
import { navigate } from '../router.tsx';

const STEPS = ['welcome', 'mode', 'schedule', 'safety', 'review'] as const;
const STEP_KEYS: Record<(typeof STEPS)[number], string[]> = {
  welcome: ['theme', 'language'],
  mode: ['mode'],
  schedule: ['addSchedule', 'addSchedule.days', 'addSchedule.time', 'addSchedule.timeZone', 'batchSize', 'maxPerDay'],
  safety: ['observationHours', 'protectedIntervalHours', 'circuitBreakerThreshold', 'remediationTimeoutHours'],
  review: [],
};
const PENDING_KEY = 'exlic.setup.request';
// Kept while the Admin reads the guide.
const DRAFT_KEY = 'exlic.setup.draft';

export default function SetupPage() {
  const { data, error, reload } = useQuery<Settings>('/settings');
  const { t } = useI18n();
  return (
    <>
      <PageHeader title={t('setup.title')} subtitle={t('setup.subtitle')} />
      {error && <ErrorState error={error} onRetry={reload} />}
      {!data ? !error && <Section><LoadingBlock rows={8} /></Section> : <Wizard current={data} />}
    </>
  );
}

/** A time zone from the config file wins; otherwise the browser's is suggested. */
function suggest(current: Settings): Settings {
  if (current.setupPrefilled.includes('addSchedule.timeZone')) return current;
  const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  return { ...current, addSchedule: { ...current.addSchedule, timeZone } };
}

function Wizard({ current }: { current: Settings }) {
  const { t, number } = useI18n();
  const { api, reloadMe } = useApp();
  const { submit } = useRequests();
  const { applyDefaults } = usePrefs();
  const [saved] = useState(() => JSON.parse(sessionStorage.getItem(DRAFT_KEY) ?? 'null') as { step: number; settings: Settings } | null);
  const form = useSettingsDraft(current, false, saved?.settings ?? suggest(current));
  const [step, setStep] = useState(saved?.step ?? 0);
  useEffect(() => sessionStorage.setItem(DRAFT_KEY, JSON.stringify({ step, settings: form.draft })), [step, form.draft]);
  const [details, setDetails] = useState(false);
  const [state, setState] = useState<{ kind: 'idle' | 'saving' | 'pending' } | { kind: 'failed'; message: string }>({ kind: 'idle' });
  const name = STEPS[step];
  const stepInvalid = STEP_KEYS[name].some((k) => form.invalid.has(k));

  useEffect(() => applyDefaults(form.draft.theme, form.draft.language), [applyDefaults, form.draft.theme, form.draft.language]);

  // Saving needs the engine to start, so the request survives a page refresh.
  const finish = async () => {
    setState({ kind: 'saving' });
    const view = await submit('completeSetup', async () => {
      const saved = sessionStorage.getItem(PENDING_KEY);
      if (saved) return JSON.parse(saved) as Submitted;
      const submitted = await api.post<Submitted>('/setup/complete', editable(form.candidate));
      sessionStorage.setItem(PENDING_KEY, JSON.stringify(submitted));
      return submitted;
    }) as RequestView | null;

    if (view?.status === 'Done') {
      sessionStorage.removeItem(PENDING_KEY);
      sessionStorage.removeItem(DRAFT_KEY);
      await reloadMe();
      navigate('/?setup=done', { replace: true });
      return;
    }
    // Another Admin may have finished first.
    const me = await reloadMe();
    if (me?.setupCompleted) {
      sessionStorage.removeItem(PENDING_KEY);
      sessionStorage.removeItem(DRAFT_KEY);
      navigate('/', { replace: true });
    } else if (!view) {
      setState({ kind: 'pending' });
    } else {
      sessionStorage.removeItem(PENDING_KEY);
      setState({ kind: 'failed', message: view.result?.error ?? t('setup.jobFailed') });
    }
  };

  useEffect(() => {
    if (sessionStorage.getItem(PENDING_KEY)) {
      setStep(STEPS.length - 1);
      finish();
    }
  }, []);

  const busy = state.kind === 'saving';
  return (
    <div className="stack">
      <ol className="stepper" aria-label={t('setup.title')}>
        {STEPS.map((s, i) => (
          <li key={s} aria-current={i === step ? 'step' : undefined} className={i < step ? 'step-done' : undefined}>
            <span className="step-number" aria-hidden="true">{i < step ? <Checkmark16Regular /> : number(i + 1)}</span>
            {t(`setup.steps.${s}`)}
          </li>
        ))}
      </ol>

      <Section title={t(`setup.steps.${name}`)}>
        {name === 'welcome' && (
          <div className="stack">
            <p>{t('setup.what')}</p>
            <p>{t('setup.does')}</p>
            <AppearanceFields form={form} />
          </div>
        )}
        {name === 'mode' && (
          <div className="stack">
            <ModeFields form={form} />
            {form.draft.mode === 'Auto' && <MessageBar intent="warning" layout="multiline"><MessageBarBody>{t('setup.autoWarning')}</MessageBarBody></MessageBar>}
          </div>
        )}
        {name === 'schedule' && (
          <div className="stack">
            <ScheduleFields form={form} />
            <BatchFields form={form} />
          </div>
        )}
        {name === 'safety' && (
          <div className="stack">
            <p>{t('setup.recommended')}</p>
            <div>
              <ToggleButton checked={details || stepInvalid} onClick={() => setDetails((d) => !d)}>{t('setup.details')}</ToggleButton>
            </div>
            {(details || stepInvalid) && <MonitoringFields form={form} />}
          </div>
        )}
        {name === 'review' && <Review settings={form.candidate} />}
      </Section>

      {state.kind === 'failed' && <MessageBar intent="error" layout="multiline"><MessageBarBody>{state.message}</MessageBarBody></MessageBar>}
      {state.kind === 'pending' && <MessageBar intent="warning" layout="multiline"><MessageBarBody>{t('setup.pending')}</MessageBarBody></MessageBar>}
      {busy && <Spinner label={t('setup.saving')} />}

      <div className="sticky-actions">
        <Button disabled={step === 0 || busy} onClick={() => setStep((s) => s - 1)}>{t('setup.back')}</Button>
        {name === 'review'
          ? <Button appearance="primary" disabled={busy || form.invalid.size > 0} onClick={finish}>
            {t(state.kind === 'pending' ? 'setup.checkAgain' : state.kind === 'failed' ? 'common.retry' : 'setup.finish')}
          </Button>
          : <Button appearance="primary" disabled={stepInvalid} onClick={() => setStep((s) => s + 1)}>{t('setup.next')}</Button>}
      </div>
    </div>
  );
}

function Review({ settings: s }: { settings: Settings }) {
  const { t, weekday, number } = useI18n();
  const yesNo = (v: boolean) => t(v ? 'setup.on' : 'setup.off');
  const rows: [string, string][] = [
    ['mode', t(`modes.${s.mode}`)],
    ['scheduleEnabled', yesNo(s.addSchedule.enabled)],
    ['days', s.addSchedule.days.map((d) => weekday(d)).join(', ')],
    ['time', `${s.addSchedule.time} (${s.addSchedule.timeZone})`],
    ['batchSize', number(s.batchSize)],
    ['maxPerDay', number(s.maxPerDay)],
    ['observationHours', number(s.observationHours)],
    ['protectedIntervalHours', number(s.protectedIntervalHours)],
    ['circuitBreakerThreshold', number(s.circuitBreakerThreshold)],
    ['remediationTimeoutHours', number(s.remediationTimeoutHours)],
    ['treatOrgRetentionAsHold', yesNo(s.treatOrgRetentionAsHold)],
  ];
  return (
    <dl className="facts">
      {rows.map(([key, value]) => (
        <div key={key} style={{ display: 'contents' }}>
          <dt>{t(`settings.${key}`)}</dt>
          <dd><bdi>{value}</bdi></dd>
        </div>
      ))}
    </dl>
  );
}
