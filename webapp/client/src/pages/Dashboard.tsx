import { useState } from 'react';
import { MessageBar, MessageBarActions, MessageBarBody, MessageBarTitle } from '@fluentui/react-components';
import { ArrowRight16Regular, Play20Regular } from '@fluentui/react-icons';
import type { Alert, Dashboard } from '../../../shared/types.ts';
import { useApp, useQuery } from '../api.ts';
import { BarList, SegmentBar } from '../components/charts.tsx';
import { ConfirmDialog, ErrorState, LoadingBlock, Ltr, PageHeader, ResultBadge, RoleButton, Section } from '../components/common.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';
import { RouterLink, useLocation } from '../router.tsx';

const STATE_COLORS = { Protected: 2, Migrated: 6, Added: 1, Queued: 7, Blocked: 4, NeedsReview: 3, Duplicate: 4, Remediating: 3, Remediated: 5, Kept: 7, Removed: 7 } as const;

const ALERT_LINKS: Record<string, { to: string; label: string }> = {
  NeedsReview: { to: '/review', label: 'dashboard.goReview' },
  AddedOutside: { to: '/users?source=Outside', label: 'dashboard.goUsers' },
  RunFailed: { to: '/activity?result=Failed', label: 'dashboard.goActivity' },
  Paused: { to: '/activity?search=CircuitBreaker', label: 'dashboard.goActivity' },
};

export default function DashboardPage() {
  const { data, error, loading, reload } = useQuery<Dashboard>('/dashboard');
  const { t, dateTime } = useI18n();
  const { api } = useApp();
  const { params } = useLocation();
  const { submit } = useRequests();
  const [confirmResume, setConfirmResume] = useState(false);
  const [resuming, setResuming] = useState(false);

  const header = <PageHeader title={t('dashboard.title')} subtitle={t('dashboard.subtitle')} onRefresh={reload} />;
  if (!data) return <>{header}{error ? <ErrorState error={error} onRetry={reload} /> : <Section><LoadingBlock rows={8} /></Section>}</>;

  const resume = async () => {
    setResuming(true);
    await submit('resume', () => api.post('/settings/resume'));
    setResuming(false);
  };
  const alerts = data.alerts.filter((a) => !(a.code === 'Paused' && data.paused));

  return (
    <>
      {header}
      {error && <ErrorState error={error} onRetry={reload} />}
      {params.get('setup') === 'done' && (
        <MessageBar intent="success" layout="multiline">
          <MessageBarBody><MessageBarTitle>{t('setup.done')}</MessageBarTitle></MessageBarBody>
          <MessageBarActions>
            <RouterLink to="/rollout">{t('setup.nextUsers')} <ArrowRight16Regular className="flip-rtl" /></RouterLink>
          </MessageBarActions>
        </MessageBar>
      )}
      {data.stale && (
        <MessageBar intent="warning" layout="multiline">
          <MessageBarBody>
            <MessageBarTitle>{t('dashboard.staleTitle')}</MessageBarTitle>
            {data.lastRunUtc ? t('dashboard.staleBody', { date: dateTime(data.lastRunUtc) }) : t('dashboard.neverRan')}
          </MessageBarBody>
        </MessageBar>
      )}
      {!data.alertsConfigured && (
        <MessageBar intent="info" layout="multiline">
          <MessageBarBody>
            <MessageBarTitle>{t('dashboard.noAlertsConfiguredTitle')}</MessageBarTitle>
            {t('dashboard.noAlertsConfiguredBody')}
          </MessageBarBody>
        </MessageBar>
      )}
      {data.paused && (
        <MessageBar intent="error" layout="multiline">
          <MessageBarBody>
            <MessageBarTitle>{t('dashboard.pausedTitle')}</MessageBarTitle>
            <Ltr>{data.pauseReason}</Ltr>
            {data.pausedUtc && <span className="muted"> · {t('dashboard.pausedSince', { date: dateTime(data.pausedUtc) })}</span>}
          </MessageBarBody>
          <MessageBarActions>
            <RoleButton role="Admin" appearance="primary" icon={<Play20Regular />} disabled={resuming} onClick={() => setConfirmResume(true)}>
              {t('dashboard.resume')}
            </RoleButton>
          </MessageBarActions>
        </MessageBar>
      )}
      <ConfirmDialog open={confirmResume} title={t('dashboard.resumeTitle')} body={t('dashboard.resumeBody')}
        confirmLabel={t('dashboard.resume')} onConfirm={resume} onClose={() => setConfirmResume(false)} />

      <Kpis data={data} />

      <Section title={t('dashboard.alerts')}>
        {alerts.length
          ? <div className="stack">{alerts.map((a, i) => <AlertBar key={`${a.code}-${i}`} alert={a} />)}</div>
          : <p className="muted">{t('dashboard.noAlerts')}</p>}
      </Section>

      <div className="grid">
        <Progress data={data} />
        <UsersByState data={data} />
        <PreventedVsRemediated data={data} />
        <Section title={t('dashboard.runs')}>
          <dl className="facts">
            <dt>{t('dashboard.lastRun')}</dt><dd>{dateTime(data.lastRunUtc)}</dd>
            <dt>{t('dashboard.lastAction')}</dt>
            <dd>{data.lastRunAction ? t(`runActions.${data.lastRunAction}.title`, undefined, data.lastRunAction) : t('common.notAvailable')}</dd>
            <dt>{t('dashboard.lastResult')}</dt><dd><ResultBadge result={data.lastRunResult} /></dd>
            <dt>{t('dashboard.nextRun')}</dt><dd>{dateTime(data.nextRunUtc)}</dd>
            <dt>{t('dashboard.mode')}</dt><dd><RouterLink to="/settings">{t(`modes.${data.mode}`)}</RouterLink></dd>
          </dl>
        </Section>
      </div>

      <Section title={t('dashboard.recent')} actions={<RouterLink to="/activity">{t('common.viewAll')}</RouterLink>}>
        {loading && !data.recent.length ? <LoadingBlock /> : data.recent.length ? (
          <ul className="activity">
            {data.recent.map((e) => (
              <li key={e.id}>
                <span>
                  <strong>{t(`audit.${e.action}`, undefined, e.action)}</strong>
                  {e.targetUpn && <> · {e.targetId
                    ? <RouterLink to={`/users/${e.targetId}`}><Ltr>{e.targetUpn}</Ltr></RouterLink>
                    : <Ltr>{e.targetUpn}</Ltr>}</>}
                </span>
                <span className="muted small">{dateTime(e.timeUtc)}</span>
              </li>
            ))}
          </ul>
        ) : <p className="muted">{t('dashboard.noRecent')}</p>}
      </Section>
    </>
  );
}

function AlertBar({ alert }: { alert: Alert }) {
  const { t } = useI18n();
  const link = ALERT_LINKS[alert.code];
  const params = Object.fromEntries(alert.args.map((a, i) => [String(i), a]));
  return (
    <MessageBar intent={alert.severity === 'error' ? 'error' : 'warning'} layout="multiline">
      <MessageBarBody>{t(`alerts.${alert.code}`, params, `${alert.code} ${alert.args.join(' ')}`)}</MessageBarBody>
      {link && (
        <MessageBarActions>
          <RouterLink to={link.to}>{t(link.label)} <ArrowRight16Regular className="flip-rtl" aria-hidden /></RouterLink>
        </MessageBarActions>
      )}
    </MessageBar>
  );
}

function Kpis({ data }: { data: Dashboard }) {
  const { t, number } = useI18n();
  const c = data.counts;
  const items = [
    { key: 'protected', value: data.progress.protected, to: '/users?state=Protected', color: 2 },
    { key: 'observing', value: c.Added ?? 0, to: '/users?state=Added', color: 1 },
    { key: 'queued', value: c.Queued ?? 0, to: '/users?state=Queued', color: 7 },
    { key: 'blocked', value: c.Blocked ?? 0, to: '/users?state=Blocked', color: 4 },
    { key: 'needsReview', value: c.NeedsReview ?? 0, to: '/review', color: 3 },
    { key: 'prevented', value: data.counters.prevented, to: '/reports', color: 6 },
    { key: 'remediated', value: data.counters.remediated, to: '/reports', color: 5 },
  ];
  return (
    <ul className="kpis" aria-label={t('dashboard.kpis')}>
      {items.map((k) => (
        <li key={k.key}>
          <RouterLink to={k.to} className="kpi" style={{ '--accent': `var(--chart-${k.color})` } as React.CSSProperties}>
            <span className="kpi-label">{t(`dashboard.${k.key}`)}</span>
            <span className="kpi-value">{number(k.value)}</span>
          </RouterLink>
        </li>
      ))}
    </ul>
  );
}

function Progress({ data }: { data: Dashboard }) {
  const { t, number, percent } = useI18n();
  const { queued, added, protected: done, total } = data.progress;
  const summary = t('dashboard.progressText', { protected: number(done), total: number(total), percent: percent(total ? done / total : 0) });
  return (
    <Section title={t('dashboard.progressTitle')}>
      <p>{summary}</p>
      <SegmentBar summary={summary} segments={[
        { key: 'protected', label: t('dashboard.protected'), value: done, color: 2 },
        { key: 'added', label: t('dashboard.observing'), value: added, color: 1 },
        { key: 'queued', label: t('dashboard.queued'), value: queued, color: 7 },
        { key: 'other', label: t('dashboard.progressOther'), value: Math.max(0, total - done - added - queued), color: 3 },
      ]} />
    </Section>
  );
}

function UsersByState({ data }: { data: Dashboard }) {
  const { t } = useI18n();
  return (
    <Section title={t('dashboard.byState')}>
      <BarList label={t('dashboard.byState')} items={(Object.keys(STATE_COLORS) as (keyof typeof STATE_COLORS)[])
        .filter((s) => data.counts[s])
        .map((s) => ({ key: s, label: t(`states.${s}`), value: data.counts[s]!, color: STATE_COLORS[s], href: `/users?state=${s}` }))} />
    </Section>
  );
}

function PreventedVsRemediated({ data }: { data: Dashboard }) {
  const { t } = useI18n();
  return (
    <Section title={t('dashboard.compare')} actions={<RouterLink to="/reports">{t('nav.reports')}</RouterLink>}>
      <BarList label={t('dashboard.compare')} items={[
        { key: 'prevented', label: t('dashboard.prevented'), value: data.counters.prevented, color: 6 },
        { key: 'remediated', label: t('dashboard.remediated'), value: data.counters.remediated, color: 5 },
      ]} />
      <p className="muted small">{t('dashboard.preventedHelp')}</p>
      <p className="muted small">{t('dashboard.remediatedHelp')}</p>
    </Section>
  );
}
