import { Fragment, useState } from 'react';
import {
  Button, Dropdown, Field, Input, MessageBar, MessageBarBody, Option, SearchBox, Table, TableBody, TableCell,
  TableHeader, TableHeaderCell, TableRow,
} from '@fluentui/react-components';
import { ChevronDown20Regular, ChevronRight20Regular } from '@fluentui/react-icons';
import type { ActivityPage, AuditEntry } from '../../../shared/types.ts';
import { queryString, useDebounced, useQuery } from '../api.ts';
import {
  EmptyState, ErrorState, LoadingBlock, Ltr, PageHeader, Pagination, ResultBadge, Section, TableScroll,
} from '../components/common.tsx';
import { dictionaries } from '../i18n/core.ts';
import { useI18n } from '../prefs.tsx';
import { RouterLink, useLocation } from '../router.tsx';

const RESULTS = ['Success', 'Failed', 'Denied', 'Skipped'];
const PAGE_SIZE = 25;
const ACTIONS = Object.keys((dictionaries.en as { audit: Record<string, string> }).audit);
/** Recent entries load quickly; clearing the date searches everything the app shows. */
const DEFAULT_DAYS = 30;
const defaultFrom = () => new Date(Date.now() - DEFAULT_DAYS * 86_400_000).toISOString().slice(0, 10);

export default function ActivityPageView() {
  const { params } = useLocation();
  const { t } = useI18n();
  const initial = () => ({
    search: params.get('search') ?? '', action: params.get('action') ?? '', actor: params.get('actor') ?? '',
    result: params.get('result') ?? '', from: params.get('from') ?? defaultFrom(), to: params.get('to') ?? '',
  });
  const [filters, setFilters] = useState(initial);
  const [page, setPage] = useState(1);
  const debounced = useDebounced(filters);
  const set = (key: keyof typeof filters, value: string) => {
    setFilters((f) => ({ ...f, [key]: value }));
    setPage(1);
  };
  const { data, error, loading, reload } = useQuery<ActivityPage>(`/activity${queryString({ ...debounced, page, pageSize: PAGE_SIZE })}`);
  const action = (a: string) => t(`audit.${a}`, undefined, a);

  return (
    <>
      <PageHeader title={t('activity.title')} subtitle={t('activity.subtitle')} onRefresh={reload} />
      <Section>
        <div className="toolbar" role="search">
          <Field label={t('activity.search')} className="grow">
            <SearchBox value={filters.search} onChange={(_, d) => set('search', d.value)} />
          </Field>
          <Field label={t('activity.action')}>
            <Dropdown value={filters.action ? action(filters.action) : t('activity.allActions')} selectedOptions={[filters.action]}
              onOptionSelect={(_, d) => set('action', d.optionValue ?? '')}>
              <Option value="">{t('activity.allActions')}</Option>
              {ACTIONS.map((a) => <Option key={a} value={a}>{action(a)}</Option>)}
            </Dropdown>
          </Field>
          <Field label={t('activity.actor')}>
            <Input value={filters.actor} onChange={(_, d) => set('actor', d.value)} />
          </Field>
          <Field label={t('activity.result')}>
            <Dropdown value={filters.result ? t(`results.${filters.result}`, undefined, filters.result) : t('activity.allResults')}
              selectedOptions={[filters.result]} onOptionSelect={(_, d) => set('result', d.optionValue ?? '')}>
              <Option value="">{t('activity.allResults')}</Option>
              {RESULTS.map((r) => <Option key={r} value={r}>{t(`results.${r}`)}</Option>)}
            </Dropdown>
          </Field>
          <Field label={t('activity.from')}>
            <Input type="date" value={filters.from} max={filters.to || undefined} onChange={(_, d) => set('from', d.value)} />
          </Field>
          <Field label={t('activity.to')}>
            <Input type="date" value={filters.to} min={filters.from || undefined} onChange={(_, d) => set('to', d.value)} />
          </Field>
          <Button appearance="subtle" onClick={() => { setFilters({ search: '', action: '', actor: '', result: '', from: '', to: '' }); setPage(1); }}>
            {t('activity.clear')}
          </Button>
        </div>
        <p className="small muted">{t('activity.scope')}</p>
      </Section>
      <Section>
        {error && <ErrorState error={error} onRetry={reload} />}
        {data?.truncated && <MessageBar intent="info"><MessageBarBody>{t('activity.truncated')}</MessageBarBody></MessageBar>}
        {!data ? loading && <LoadingBlock rows={8} /> : data.items.length === 0 ? <EmptyState title={t('activity.empty')} /> : (
          <>
            <ActivityTable entries={data.items} busy={loading} />
            <Pagination page={page} pageSize={PAGE_SIZE} total={data.total} onPage={setPage} />
          </>
        )}
      </Section>
    </>
  );
}

function ActivityTable({ entries, busy }: { entries: AuditEntry[]; busy: boolean }) {
  const { t, dateTime, rtl } = useI18n();
  const [open, setOpen] = useState<Set<string>>(new Set());
  const toggle = (id: string) => setOpen((s) => {
    const next = new Set(s);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });
  return (
    <TableScroll label={t('activity.tableLabel')}>
      <Table aria-label={t('activity.tableLabel')} aria-busy={busy} size="small">
        <TableHeader>
          <TableRow>
            <TableHeaderCell style={{ width: 40 }}><span className="visually-hidden">{t('activity.details')}</span></TableHeaderCell>
            <TableHeaderCell style={{ width: 150 }}>{t('activity.time')}</TableHeaderCell>
            <TableHeaderCell style={{ width: '18%' }}>{t('activity.actor')}</TableHeaderCell>
            <TableHeaderCell style={{ width: '18%' }}>{t('activity.action')}</TableHeaderCell>
            <TableHeaderCell style={{ width: '18%' }}>{t('activity.target')}</TableHeaderCell>
            <TableHeaderCell style={{ width: 100 }}>{t('activity.result')}</TableHeaderCell>
          </TableRow>
        </TableHeader>
        <TableBody>
          {entries.map((e) => {
            const expanded = open.has(e.id);
            return (
              <Fragment key={e.id}>
                <TableRow>
                  <TableCell>
                    <Button appearance="subtle" size="small" aria-expanded={expanded}
                      aria-label={t(expanded ? 'activity.collapse' : 'activity.expand')}
                      icon={expanded ? <ChevronDown20Regular /> : <ChevronRight20Regular className={rtl ? 'flip-rtl' : undefined} />}
                      onClick={() => toggle(e.id)} />
                  </TableCell>
                  <TableCell>{dateTime(e.timeUtc)}</TableCell>
                  <TableCell>{e.actorType === 'user' ? <Ltr>{e.actor}</Ltr> : t(`actorTypes.${e.actorType}`, undefined, e.actor)}</TableCell>
                  <TableCell>{t(`audit.${e.action}`, undefined, e.action)}</TableCell>
                  <TableCell>
                    {e.targetId && e.targetUpn ? <RouterLink to={`/users/${e.targetId}`}><Ltr>{e.targetUpn}</Ltr></RouterLink> : <Ltr>{e.targetUpn}</Ltr>}
                  </TableCell>
                  <TableCell><ResultBadge result={e.result} /></TableCell>
                </TableRow>
                {expanded && (
                  <TableRow>
                    <TableCell colSpan={6}>
                      <div className="stack" style={{ padding: '8px 0' }}>
                        {e.details && <div><strong>{t('activity.details')}: </strong><bdi>{e.details}</bdi></div>}
                        <div className="grid">
                          <Json label={t('activity.before')} value={e.before} />
                          <Json label={t('activity.after')} value={e.after} />
                        </div>
                        <div className="small muted">
                          {t('activity.actorType')}: {t(`actorTypes.${e.actorType}`, undefined, e.actorType)} · {t('activity.runId')}: <Ltr className="mono">{e.runId}</Ltr>
                        </div>
                      </div>
                    </TableCell>
                  </TableRow>
                )}
              </Fragment>
            );
          })}
        </TableBody>
      </Table>
    </TableScroll>
  );
}

function Json({ label, value }: { label: string; value: string }) {
  const { t } = useI18n();
  let pretty = value;
  try {
    if (value) pretty = JSON.stringify(JSON.parse(value), null, 2);
  } catch {
    // Not JSON (for example truncated): show as is.
  }
  return (
    <div>
      <strong>{label}</strong>
      {pretty ? <pre className="json" tabIndex={0}>{pretty}</pre> : <p className="muted">{t('common.none')}</p>}
    </div>
  );
}
