import { useEffect, useId, useState } from 'react';
import {
  Badge, Button, Checkbox, Field, MessageBar, MessageBarBody, SearchBox, Spinner, Tab, TabList, Table,
  TableBody, TableCell, TableHeader, TableHeaderCell, TableRow,
} from '@fluentui/react-components';
import { Add16Regular, ArrowRight20Regular, Checkmark16Regular, CheckmarkCircle20Filled, Dismiss16Regular, DismissCircle20Filled } from '@fluentui/react-icons';
import {
  ID_LIMIT, type Candidate, type DirectoryGroup, type PreflightItem, type RequestView, type Settings,
} from '../../../shared/types.ts';
import { queryString, useApp, useCan, useDebounced, useQuery } from '../api.ts';
import {
  EmptyState, ErrorState, LoadingBlock, Ltr, PageHeader, ReasonList, Rich, Section, StateBadge, TableScroll,
} from '../components/common.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests, type SubmitResult } from '../requests.tsx';
import { RouterLink } from '../router.tsx';
import { extractUpns } from '../utils/csv.ts';

const MAX_FILE = 1_000_000;
type Selection = Map<string, Candidate>;
interface Progress { running: boolean; jobStatus?: string | null; view?: RequestView }

export default function RolloutPage() {
  const can = useCan();
  const { t } = useI18n();
  if (!can('Operator')) {
    return (
      <>
        <PageHeader title={t('rollout.title')} />
        <Section><EmptyState title={t('common.requiresOperator')} /></Section>
      </>
    );
  }
  return <Wizard />;
}

function Wizard() {
  const { t, number } = useI18n();
  const { api } = useApp();
  const { submit } = useRequests();
  const [step, setStep] = useState(1);
  const [selected, setSelected] = useState<Selection>(new Map());
  const [preflight, setPreflight] = useState<Progress>({ running: false });
  const [queued, setQueued] = useState<Progress>({ running: false });

  const add = (users: Candidate[]) => setSelected((current) => {
    const next = new Map(current);
    for (const u of users) if (next.size < ID_LIMIT) next.set(u.id, u);
    return next;
  });
  const remove = (id: string) => setSelected((current) => {
    const next = new Map(current);
    next.delete(id);
    return next;
  });

  const track = async (set: (p: Progress) => void, name: 'preflight' | 'queue', ids: string[]) => {
    set({ running: true, jobStatus: 'Starting' });
    const result: SubmitResult = await submit(name,
      () => api.post(`/rollout/${name}`, { ids }),
      (view) => set({ running: view.status === 'Pending', jobStatus: view.jobStatus, view }));
    set({ running: false, view: result && result !== 'unchanged' ? result : undefined });
  };

  const runPreflight = () => {
    setStep(2);
    void track(setPreflight, 'preflight', [...selected.keys()]);
  };
  const queue = (ids: string[]) => {
    setStep(3);
    void track(setQueued, 'queue', ids);
  };
  const startOver = () => {
    setSelected(new Map());
    setPreflight({ running: false });
    setQueued({ running: false });
    setStep(1);
  };

  return (
    <>
      <PageHeader title={t('rollout.title')} subtitle={t('rollout.subtitle')} />
      <ol className="stepper" aria-label={t('rollout.stepsLabel')}>
        {[1, 2, 3].map((n) => (
          <li key={n} aria-current={step === n ? 'step' : undefined} className={n < step ? 'step-done' : undefined}>
            <span className="step-number" aria-hidden="true">{n < step ? <Checkmark16Regular /> : number(n)}</span>
            {t(`rollout.step${n}`)}
          </li>
        ))}
      </ol>
      <div className="split">
        <div className="stack">
          {step === 1 && <Choose selected={selected} add={add} />}
          {step === 2 && <Preflight progress={preflight} onBack={() => setStep(1)} onQueue={queue} />}
          {step === 3 && <QueueResult progress={queued} onStartOver={startOver} onBack={() => setStep(2)} />}
        </div>
        <div className="stack">
          {step === 1 && <SelectedList selected={selected} remove={remove} clear={() => setSelected(new Map())} onNext={runPreflight} />}
          <Summary />
        </div>
      </div>
    </>
  );
}

function Choose({ selected, add }: { selected: Selection; add: (users: Candidate[]) => void }) {
  const { t } = useI18n();
  const [tab, setTab] = useState<'search' | 'csv' | 'group'>('search');
  return (
    <Section title={t('rollout.step1')}>
      <TabList selectedValue={tab} onTabSelect={(_, d) => setTab(d.value as typeof tab)}>
        <Tab value="search">{t('rollout.tabSearch')}</Tab>
        <Tab value="csv">{t('rollout.tabCsv')}</Tab>
        <Tab value="group">{t('rollout.tabGroup')}</Tab>
      </TabList>
      <div style={{ paddingTop: 12 }} role="tabpanel">
        {tab === 'search' && <SearchTab selected={selected} add={add} />}
        {tab === 'csv' && <CsvTab add={add} />}
        {tab === 'group' && <GroupTab selected={selected} add={add} />}
      </div>
    </Section>
  );
}

function CandidateList({ users, selected, add }: { users: Candidate[]; selected: Selection; add: (u: Candidate[]) => void }) {
  const { t } = useI18n();
  return (
    <ul className="result-list">
      {users.map((u) => (
        <li key={u.id}>
          <div>
            <div><bdi><strong>{u.displayName}</strong></bdi> <Ltr className="muted small">{u.upn}</Ltr></div>
            <div className="row small">
              <Badge appearance="tint" color={u.synced ? 'success' : 'danger'}>{t(u.synced ? 'rollout.synced' : 'rollout.notSynced')}</Badge>
              <span className="muted">
                {u.usageLocation ? t('rollout.usageLocation', { value: u.usageLocation }) : t('rollout.noUsageLocation')}
              </span>
              {u.state && <StateBadge state={u.state} />}
              {u.blocked && <Badge appearance="tint" color="danger">{t('rollout.blockedUser')}</Badge>}
            </div>
          </div>
          {selected.has(u.id)
            ? <Badge appearance="outline" icon={<Checkmark16Regular />}>{t('rollout.added')}</Badge>
            : <Button size="small" icon={<Add16Regular />} onClick={() => add([u])}>{t('rollout.add')}</Button>}
        </li>
      ))}
    </ul>
  );
}

function SearchTab({ selected, add }: { selected: Selection; add: (u: Candidate[]) => void }) {
  const { t } = useI18n();
  const [term, setTerm] = useState('');
  const q = useDebounced(term.trim());
  const { data, error, loading } = useQuery<{ items: Candidate[] }>(q.length >= 2 ? `/candidates/search${queryString({ q })}` : null);
  return (
    <div className="stack">
      <Field label={t('rollout.searchLabel')} hint={t('rollout.searchHint')}>
        <SearchBox value={term} onChange={(_, d) => setTerm(d.value)} />
      </Field>
      <div aria-live="polite">
        {error && <ErrorState error={error} />}
        {loading && <Spinner size="tiny" label={t('app.loading')} />}
        {!loading && q.length >= 2 && data && (data.items.length
          ? <CandidateList users={data.items} selected={selected} add={add} />
          : <p className="muted">{t('rollout.noResults')}</p>)}
      </div>
    </div>
  );
}

function CsvTab({ add }: { add: (u: Candidate[]) => void }) {
  const { t } = useI18n();
  const { api } = useApp();
  const { notifyError } = useRequests();
  const inputId = useId();
  const [busy, setBusy] = useState(false);
  const [report, setReport] = useState<{ found: number; unknown: string[]; invalid: string[]; truncated: boolean; empty: boolean }>();

  const load = async (file: File) => {
    setBusy(true);
    setReport(undefined);
    try {
      const text = await file.slice(0, MAX_FILE).text();
      const { upns, invalid } = extractUpns(text);
      const truncated = upns.length > ID_LIMIT || file.size > MAX_FILE;
      if (!upns.length) {
        setReport({ found: 0, unknown: [], invalid, truncated: false, empty: true });
        return;
      }
      const res = await api.post<{ items: Candidate[]; unknown: string[] }>('/candidates/resolve', { upns: upns.slice(0, ID_LIMIT) });
      add(res.items);
      setReport({ found: res.items.length, unknown: res.unknown, invalid, truncated, empty: false });
    } catch (error) {
      notifyError(error);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="stack">
      <div>
        <label htmlFor={inputId}>{t('rollout.csvLabel')}</label>
        <input id={inputId} className="file-input" type="file" accept=".csv,.txt,text/csv,text/plain" disabled={busy}
          onChange={(e) => { const file = e.target.files?.[0]; e.target.value = ''; if (file) void load(file); }} />
      </div>
      <div aria-live="polite" className="stack">
        {busy && <Spinner size="tiny" label={t('app.loading')} />}
        {report && !report.empty && <p>{t('rollout.csvResult', { found: report.found })}</p>}
        {report?.empty && <p>{t('rollout.csvEmpty')}</p>}
        {report?.truncated && <MessageBar intent="warning"><MessageBarBody>{t('rollout.csvTooMany', { max: ID_LIMIT })}</MessageBarBody></MessageBar>}
        {!!report?.unknown.length && <Problems title={t('rollout.csvUnknown', { count: report.unknown.length })} items={report.unknown} />}
        {!!report?.invalid.length && <Problems title={t('rollout.csvInvalid', { count: report.invalid.length })} items={report.invalid} />}
      </div>
    </div>
  );
}

const Problems = ({ title, items }: { title: string; items: string[] }) => (
  <details>
    <summary>{title}</summary>
    <ul>{items.slice(0, 100).map((v, i) => <li key={i}><Ltr>{v}</Ltr></li>)}</ul>
  </details>
);

function GroupTab({ selected, add }: { selected: Selection; add: (u: Candidate[]) => void }) {
  const { t, number } = useI18n();
  const [term, setTerm] = useState('');
  const [group, setGroup] = useState<DirectoryGroup>();
  const q = useDebounced(term.trim());
  const groups = useQuery<{ items: DirectoryGroup[] }>(q.length >= 2 ? `/groups/search${queryString({ q })}` : null);
  const members = useQuery<{ items: Candidate[]; truncated: boolean }>(group ? `/groups/${group.id}/members` : null);
  useEffect(() => setGroup(undefined), [q]);

  return (
    <div className="stack">
      <Field label={t('rollout.groupLabel')} hint={t('rollout.searchHint')}>
        <SearchBox value={term} onChange={(_, d) => setTerm(d.value)} />
      </Field>
      {groups.loading && <Spinner size="tiny" label={t('app.loading')} />}
      {groups.error && <ErrorState error={groups.error} />}
      {!group && q.length >= 2 && groups.data && (
        groups.data.items.length ? (
          <ul className="result-list">
            {groups.data.items.map((g) => (
              <li key={g.id}>
                <div><bdi><strong>{g.displayName}</strong></bdi><div className="muted small"><bdi>{g.description}</bdi></div></div>
                <Button size="small" onClick={() => setGroup(g)}>{t('rollout.loadMembers')}</Button>
              </li>
            ))}
          </ul>
        ) : <p className="muted">{t('rollout.noResults')}</p>
      )}
      {group && (
        <div aria-live="polite">
          {members.error && <ErrorState error={members.error} onRetry={members.reload} />}
          {members.loading ? <LoadingBlock /> : members.data && (
            <>
              <div className="row">
                <span><Rich text={t('rollout.members')} values={{ count: number(members.data.items.length), group: <bdi><strong>{group.displayName}</strong></bdi> }} /></span>
                <Button appearance="primary" size="small" onClick={() => add(members.data!.items)} disabled={!members.data.items.length}>
                  {t('rollout.addAll')}
                </Button>
              </div>
              {members.data.truncated && <p className="muted small">{t('rollout.truncated')}</p>}
              <CandidateList users={members.data.items} selected={selected} add={add} />
            </>
          )}
        </div>
      )}
    </div>
  );
}

function SelectedList({ selected, remove, clear, onNext }:
  { selected: Selection; remove: (id: string) => void; clear: () => void; onNext: () => void }) {
  const { t, number, rtl } = useI18n();
  return (
    <Section title={t('rollout.selected', { count: number(selected.size) })}
      actions={selected.size > 0 && <Button size="small" appearance="subtle" onClick={clear}>{t('rollout.clearAll')}</Button>}>
      {selected.size ? (
        <ul className="result-list">
          {[...selected.values()].map((u) => (
            <li key={u.id}>
              <div><bdi>{u.displayName}</bdi><div className="muted small"><Ltr>{u.upn}</Ltr></div></div>
              <Button size="small" appearance="subtle" icon={<Dismiss16Regular />} aria-label={t('rollout.removeUser', { name: u.displayName })}
                onClick={() => remove(u.id)} />
            </li>
          ))}
        </ul>
      ) : <p className="muted">{t('rollout.selectedEmpty')}</p>}
      {selected.size >= ID_LIMIT && <p className="muted small">{t('rollout.limit', { max: ID_LIMIT })}</p>}
      <Button appearance="primary" style={{ marginTop: 12 }} disabled={!selected.size} onClick={onNext}
        icon={<ArrowRight20Regular className={rtl ? 'flip-rtl' : undefined} />} iconPosition="after">
        {t('rollout.runPreflight')}
      </Button>
    </Section>
  );
}

function JobProgress({ progress, message }: { progress: Progress; message: string }) {
  const { t } = useI18n();
  const status = progress.jobStatus ?? 'Unknown';
  return (
    <div className="stack" role="status" aria-live="polite">
      <Spinner size="small" label={message} />
      <span className="muted small">{t('run.status')}: {t(`jobStatus.${status}`, undefined, status)}</span>
    </div>
  );
}

function RequestProblem({ progress }: { progress: Progress }) {
  const { t } = useI18n();
  const error = progress.view?.result?.error;
  return (
    <MessageBar intent={error ? 'error' : 'warning'} layout="multiline">
      <MessageBarBody>{error ? <bdi>{error}</bdi> : t('requests.timedOut')}</MessageBarBody>
    </MessageBar>
  );
}

function Preflight({ progress, onBack, onQueue }: { progress: Progress; onBack: () => void; onQueue: (ids: string[]) => void }) {
  const { t, number } = useI18n();
  const [excluded, setExcluded] = useState<Set<string>>(new Set());
  const items: PreflightItem[] = progress.view?.result?.items ?? [];
  const passing = items.filter((i) => i.passed);
  const chosen = passing.filter((i) => !excluded.has(i.id));

  return (
    <Section title={t('rollout.results')}>
      {progress.running ? <JobProgress progress={progress} message={t('rollout.running')} />
        : progress.view?.status !== 'Done' ? <RequestProblem progress={progress} />
          : (
            <div className="stack">
              <div className="row" role="status">
                <Badge appearance="filled" color="success">{t('rollout.passedCount', { count: number(passing.length) })}</Badge>
                <Badge appearance="filled" color="danger">{t('rollout.failedCount', { count: number(items.length - passing.length) })}</Badge>
              </div>
              <TableScroll label={t('rollout.results')}>
                <Table aria-label={t('rollout.results')}>
                  <TableHeader>
                    <TableRow>
                      <TableHeaderCell style={{ width: 44 }} />
                      <TableHeaderCell style={{ width: '34%' }}>{t('users.user')}</TableHeaderCell>
                      <TableHeaderCell style={{ width: 110 }}>{t('rollout.result')}</TableHeaderCell>
                      <TableHeaderCell>{t('rollout.reasons')}</TableHeaderCell>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {items.map((i) => (
                      <TableRow key={i.id}>
                        <TableCell>
                          {i.passed && <Checkbox aria-label={t('users.select', { name: i.displayName })} checked={!excluded.has(i.id)}
                            onChange={(_, d) => setExcluded((s) => {
                              const next = new Set(s);
                              if (d.checked) next.delete(i.id); else next.add(i.id);
                              return next;
                            })} />}
                        </TableCell>
                        <TableCell>
                          <div className="cell-user"><bdi>{i.displayName}</bdi><Ltr className="muted small">{i.upn || i.id}</Ltr></div>
                        </TableCell>
                        <TableCell>
                          <span className="row">
                            {i.passed
                              ? <><CheckmarkCircle20Filled color="var(--chart-2)" aria-hidden />{t('rollout.passed')}</>
                              : <><DismissCircle20Filled color="var(--chart-4)" aria-hidden />{t('rollout.failed')}</>}
                          </span>
                        </TableCell>
                        <TableCell>
                          {i.passed ? <Ltr className="mono muted">{i.exchangeGuid ?? ''}</Ltr> : <ReasonList reasons={i.reasons ?? []} />}
                        </TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </TableScroll>
            </div>
          )}
      <div className="row" style={{ marginTop: 12 }}>
        <Button onClick={onBack} disabled={progress.running}>{t('common.back')}</Button>
        {progress.view?.status === 'Done' && (
          <Button appearance="primary" disabled={!chosen.length} onClick={() => onQueue(chosen.map((i) => i.id))}>
            {t('rollout.queuePassing', { count: number(chosen.length) })}
          </Button>
        )}
      </div>
    </Section>
  );
}

function QueueResult({ progress, onStartOver, onBack }: { progress: Progress; onStartOver: () => void; onBack: () => void }) {
  const { t, number } = useI18n();
  const result = progress.view?.result;
  return (
    <Section title={t('rollout.step3')}>
      {progress.running ? <JobProgress progress={progress} message={t('rollout.queueing')} />
        : progress.view?.status !== 'Done' ? <><RequestProblem progress={progress} /><Button onClick={onBack}>{t('common.back')}</Button></>
          : (
            <div className="stack" role="status">
              <p><CheckmarkCircle20Filled color="var(--chart-2)" aria-hidden /> {t('rollout.queuedCount', { count: number(result?.queued ?? 0) })}</p>
              {!!result?.skipped?.length && (
                <div>
                  <strong>{t('rollout.skipped')}</strong>
                  <ul>{result.skipped.map((s) => <li key={s}><Ltr>{s}</Ltr></li>)}</ul>
                </div>
              )}
              <div className="row">
                <Button appearance="primary" onClick={onStartOver}>{t('rollout.startOver')}</Button>
                <RouterLink to="/users?state=Queued">{t('rollout.viewUsers')}</RouterLink>
              </div>
            </div>
          )}
    </Section>
  );
}

function Summary() {
  const { t, number, weekday } = useI18n();
  const { data } = useQuery<Settings>('/settings');
  return (
    <Section title={t('rollout.summary')}>
      {!data ? <LoadingBlock rows={3} /> : (
        <div className="stack">
          <dl className="facts">
            <dt>{t('settings.batchSize')}</dt><dd>{number(data.batchSize)}</dd>
            <dt>{t('settings.maxPerDay')}</dt><dd>{number(data.maxPerDay)}</dd>
            <dt>{t('settings.schedule')}</dt>
            <dd>{data.addSchedule.enabled
              ? <Rich text={t('rollout.scheduleText')} values={{
                days: data.addSchedule.days.map(weekday).join(', '),
                time: <Ltr>{data.addSchedule.time}</Ltr>,
                timeZone: <Ltr>{data.addSchedule.timeZone}</Ltr>,
              }} />
              : t('rollout.scheduleOff')}</dd>
          </dl>
          <RouterLink to="/settings">{t('rollout.editSettings')}</RouterLink>
        </div>
      )}
    </Section>
  );
}
