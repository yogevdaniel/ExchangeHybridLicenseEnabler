import { useEffect, useState } from 'react';
import { Badge, Spinner, Table, TableBody, TableCell, TableHeader, TableHeaderCell, TableRow } from '@fluentui/react-components';
import { ArrowSync24Regular, Broom24Regular, PeopleAdd24Regular, Play20Regular, ShieldCheckmark24Regular } from '@fluentui/react-icons';
import { RUN_ACTIONS, type RunAction } from '../../../shared/types.ts';
import { useApp, useCan } from '../api.ts';
import { ConfirmDialog, EmptyState, Ltr, PageHeader, RoleButton, Section, TableScroll } from '../components/common.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';

interface Job { name: string; action: RunAction; status: string; started: string }

// Kept across page navigation for this browser session.
let history: Job[] = [];
const FINAL = ['Completed', 'Failed', 'Stopped', 'Suspended'];
const ICONS = { Preflight: <ShieldCheckmark24Regular />, AddBatch: <PeopleAdd24Regular />, Monitor: <ArrowSync24Regular />, Remediate: <Broom24Regular /> };
const CONFIRM: RunAction[] = ['AddBatch', 'Remediate'];

export default function RunPage() {
  const { t, dateTime } = useI18n();
  const can = useCan();
  const { api, refreshAll } = useApp();
  const { notifyError } = useRequests();
  const [jobs, setJobs] = useState<Job[]>(history);
  const [starting, setStarting] = useState<RunAction>();
  const [confirm, setConfirm] = useState<RunAction>();
  const [announcement, setAnnouncement] = useState('');

  const update = (next: (current: Job[]) => Job[]) => {
    history = next(history);
    setJobs(history);
  };

  const open = jobs.filter((j) => !FINAL.includes(j.status)).map((j) => j.name).join(',');
  useEffect(() => {
    if (!open) return;
    const timer = setInterval(async () => {
      for (const name of open.split(',')) {
        try {
          const { status } = await api.get<{ status: string }>(`/jobs/${name}`);
          const job = history.find((j) => j.name === name);
          if (!job || job.status === status) continue;
          update((current) => current.map((j) => (j.name === name ? { ...j, status } : j)));
          setAnnouncement(t('run.announce', { action: t(`runActions.${job.action}.title`), status: t(`jobStatus.${status}`, undefined, status) }));
          if (FINAL.includes(status)) refreshAll();
        } catch {
          // Transient errors: try again on the next tick.
        }
      }
    }, 2000);
    return () => clearInterval(timer);
  }, [open, api, t]);

  const start = async (action: RunAction) => {
    setStarting(action);
    try {
      const { jobName } = await api.post<{ jobName: string }>('/run', { action });
      update((current) => [{ name: jobName, action, status: 'Starting', started: new Date().toISOString() }, ...current]);
      setAnnouncement(t('run.announce', { action: t(`runActions.${action}.title`), status: t('jobStatus.Starting') }));
    } catch (error) {
      notifyError(error);
    } finally {
      setStarting(undefined);
    }
  };

  if (!can('Operator')) {
    return <><PageHeader title={t('run.title')} /><Section><EmptyState title={t('common.requiresOperator')} /></Section></>;
  }

  return (
    <>
      <PageHeader title={t('run.title')} subtitle={t('run.subtitle')} />
      <div className="action-grid">
        {RUN_ACTIONS.map((action) => (
          <section key={action} className="card action-card" aria-labelledby={`run-${action}`}>
            <span aria-hidden="true">{ICONS[action]}</span>
            <h2 id={`run-${action}`}>{t(`runActions.${action}.title`)}</h2>
            <p className="muted">{t(`runActions.${action}.description`)}</p>
            <RoleButton role="Operator" appearance="primary" icon={starting === action ? <Spinner size="tiny" /> : <Play20Regular />}
              disabled={!!starting} aria-describedby={`run-${action}`}
              onClick={() => (CONFIRM.includes(action) ? setConfirm(action) : void start(action))}>
              {t('run.start')}
            </RoleButton>
          </section>
        ))}
      </div>
      <div className="visually-hidden" role="status" aria-live="polite">{announcement}</div>
      <Section title={t('run.history')}>
        {jobs.length ? (
          <TableScroll label={t('run.history')}>
            <Table aria-label={t('run.history')}>
              <TableHeader>
                <TableRow>
                  <TableHeaderCell>{t('run.action')}</TableHeaderCell>
                  <TableHeaderCell>{t('run.status')}</TableHeaderCell>
                  <TableHeaderCell>{t('run.started')}</TableHeaderCell>
                  <TableHeaderCell>{t('run.job')}</TableHeaderCell>
                </TableRow>
              </TableHeader>
              <TableBody>
                {jobs.map((j) => (
                  <TableRow key={j.name}>
                    <TableCell>{t(`runActions.${j.action}.title`)}</TableCell>
                    <TableCell>
                      <span className="row">
                        {!FINAL.includes(j.status) && <Spinner size="extra-tiny" aria-hidden="true" />}
                        <Badge appearance="tint" color={j.status === 'Completed' ? 'success' : FINAL.includes(j.status) ? 'danger' : 'informative'}>
                          {t(`jobStatus.${j.status}`, undefined, j.status)}
                        </Badge>
                      </span>
                    </TableCell>
                    <TableCell>{dateTime(j.started)}</TableCell>
                    <TableCell><Ltr className="mono">{j.name}</Ltr></TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </TableScroll>
        ) : <p className="muted">{t('run.noHistory')}</p>}
      </Section>
      <ConfirmDialog open={!!confirm} title={confirm ? t(`runActions.${confirm}.title`) : ''}
        body={confirm ? t(`runActions.${confirm}.description`) : ''} confirmLabel={t('run.start')}
        onConfirm={() => confirm && void start(confirm)} onClose={() => setConfirm(undefined)} />
    </>
  );
}
