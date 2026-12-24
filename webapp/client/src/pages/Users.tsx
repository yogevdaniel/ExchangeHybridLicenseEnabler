import { useEffect, useState } from 'react';
import {
  Badge, Button, Checkbox, Dropdown, Field, Option, SearchBox, Table, TableBody, TableCell, TableHeader,
  TableHeaderCell, TableRow,
} from '@fluentui/react-components';
import { STATES, type Page, type UserAction, type UserRecord } from '../../../shared/types.ts';
import { queryString, useApp, useCan, useDebounced, useQuery } from '../api.ts';
import {
  ConfirmDialog, EmptyState, ErrorState, LoadingBlock, Ltr, PageHeader, Pagination, Section, StateBadge, TableScroll,
} from '../components/common.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';
import { navigate, useLocation } from '../router.tsx';
import { UserPanel } from './UserPanel.tsx';

type Sort = 'upn' | 'state' | 'updatedUtc';
const PAGE_SIZE = 25;

export default function UsersPage({ userId }: { userId?: string }) {
  const { params } = useLocation();
  const { t, dateTime, reason } = useI18n();
  const { api } = useApp();
  const can = useCan();
  const { submit } = useRequests();
  const state = params.get('state') ?? '';
  const source = params.get('source') ?? '';
  const sort = (params.get('sort') as Sort) || 'upn';
  const dir = params.get('dir') === 'desc' ? 'desc' : 'asc';
  const page = Math.max(1, Number(params.get('page')) || 1);
  const [search, setSearch] = useState(params.get('search') ?? '');
  const debounced = useDebounced(search);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [confirm, setConfirm] = useState<UserAction>();

  const update = (changes: Record<string, string>) => {
    const next = { state, source, sort, dir, page: '1', search: debounced, ...changes };
    navigate(`/users${queryString(next)}`, { replace: true });
  };

  useEffect(() => {
    if (debounced !== (params.get('search') ?? '')) update({ search: debounced });
  }, [debounced]);

  const query = queryString({ search: params.get('search') ?? '', state, source, sort, dir, page, pageSize: PAGE_SIZE });
  const { data, error, loading, reload } = useQuery<Page<UserRecord>>(`/users${query}`);
  useEffect(() => setSelected(new Set()), [query]);

  const items = data?.items ?? [];
  const selectable = can('Operator');
  const allSelected = items.length > 0 && items.every((u) => selected.has(u.id));
  const toggle = (id: string) => setSelected((s) => {
    const next = new Set(s);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });
  const sortBy = (column: Sort) => update({ sort: column, dir: sort === column && dir === 'asc' ? 'desc' : 'asc' });
  const sortDirection = (column: Sort) => (sort === column ? (dir === 'asc' ? 'ascending' : 'descending') : undefined);

  const run = (action: UserAction) => {
    const ids = [...selected];
    setSelected(new Set());
    void submit(action, () => api.post('/users/actions', { action, ids }));
  };
  const closePanel = () => navigate(`/users${window.location.search}`);
  const openPanel = (id: string) => navigate(`/users/${id}${window.location.search}`);

  return (
    <>
      <PageHeader title={t('users.title')} subtitle={t('users.subtitle')} onRefresh={reload} />
      <Section>
        <div className="toolbar" role="search">
          <Field label={t('users.search')} className="grow">
            <SearchBox value={search} onChange={(_, d) => setSearch(d.value)} />
          </Field>
          <Field label={t('users.stateFilter')}>
            <Dropdown value={state ? t(`states.${state}`) : t('users.allStates')} selectedOptions={[state]}
              onOptionSelect={(_, d) => update({ state: d.optionValue ?? '' })}>
              <Option value="">{t('users.allStates')}</Option>
              {STATES.map((s) => <Option key={s} value={s}>{t(`states.${s}`)}</Option>)}
            </Dropdown>
          </Field>
          <Field label={t('users.sourceFilter')}>
            <Dropdown value={source ? t(`sources.${source}`) : t('users.allSources')} selectedOptions={[source]}
              onOptionSelect={(_, d) => update({ source: d.optionValue ?? '' })}>
              <Option value="">{t('users.allSources')}</Option>
              <Option value="App">{t('sources.App')}</Option>
              <Option value="Outside">{t('sources.Outside')}</Option>
            </Dropdown>
          </Field>
        </div>
      </Section>

      <Section>
        {error && <ErrorState error={error} onRetry={reload} />}
        {selected.size > 0 && (
          <div className="bulk-bar" role="toolbar" aria-label={t('users.selected', { count: selected.size })}>
            <strong>{t('users.selected', { count: selected.size })}</strong>
            {(['recheck', 'clearBlock', 'dequeue'] as const).map((action) => (
              <Button key={action} size="small" onClick={() => setConfirm(action)}>{t(`users.${action}`)}</Button>
            ))}
            <Button size="small" appearance="subtle" onClick={() => setSelected(new Set())}>{t('users.clearSelection')}</Button>
          </div>
        )}
        {!data ? (loading && <LoadingBlock rows={8} />) : items.length === 0 ? (
          <EmptyState title={t('users.empty')} body={t('users.emptyBody')} />
        ) : (
          <>
            <TableScroll label={t('users.tableLabel')}>
              <Table aria-label={t('users.tableLabel')} sortable aria-busy={loading}>
                <TableHeader>
                  <TableRow>
                    {selectable && (
                      // Sortable tables make header cells buttons; this one only holds the checkbox.
                      <TableHeaderCell style={{ width: 44 }} button={{ role: 'presentation', tabIndex: -1 }}>
                        <Checkbox aria-label={t('users.selectAll')} checked={allSelected ? true : selected.size ? 'mixed' : false}
                          onChange={() => setSelected(allSelected ? new Set() : new Set(items.map((u) => u.id)))} />
                      </TableHeaderCell>
                    )}
                    <TableHeaderCell sortDirection={sortDirection('upn')} onClick={() => sortBy('upn')} style={{ width: '32%' }}>{t('users.user')}</TableHeaderCell>
                    <TableHeaderCell sortDirection={sortDirection('state')} onClick={() => sortBy('state')} style={{ width: 150 }}>{t('users.state')}</TableHeaderCell>
                    <TableHeaderCell>{t('users.reason')}</TableHeaderCell>
                    <TableHeaderCell sortDirection={sortDirection('updatedUtc')} onClick={() => sortBy('updatedUtc')} style={{ width: 170 }}>{t('users.updated')}</TableHeaderCell>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {items.map((u) => (
                    <TableRow key={u.id} appearance={selected.has(u.id) ? 'brand' : 'none'}>
                      {selectable && (
                        <TableCell>
                          <Checkbox aria-label={t('users.select', { name: u.displayName })} checked={selected.has(u.id)} onChange={() => toggle(u.id)} />
                        </TableCell>
                      )}
                      <TableCell onClick={() => openPanel(u.id)} style={{ cursor: 'pointer' }}>
                        <div className="cell-user">
                          <button type="button" className="link-button" aria-label={t('users.open', { name: u.displayName })}
                            onClick={(e) => { e.stopPropagation(); openPanel(u.id); }}>
                            <bdi>{u.displayName}</bdi>
                          </button>
                          <Ltr className="small muted">{u.upn}</Ltr>
                        </div>
                      </TableCell>
                      <TableCell>
                        <div className="row">
                          <StateBadge state={u.state} />
                          {u.source === 'Outside' && <Badge appearance="outline" color="warning">{t('sources.Outside')}</Badge>}
                        </div>
                      </TableCell>
                      <TableCell>
                        {u.reasons.length ? (
                          <span className="small">
                            {reason(u.reasons[0]).message}
                            {u.reasons.length > 1 && <span className="muted"> {t('users.more', { count: u.reasons.length - 1 })}</span>}
                          </span>
                        ) : <span className="muted">{t('common.notAvailable')}</span>}
                      </TableCell>
                      <TableCell><span className="small">{dateTime(u.updatedUtc)}</span></TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            </TableScroll>
            <Pagination page={page} pageSize={PAGE_SIZE} total={data.total} onPage={(p) => update({ page: String(p) })} />
          </>
        )}
      </Section>

      <ConfirmDialog
        open={!!confirm}
        title={confirm ? t(`users.${confirm}`) : ''}
        body={confirm ? t(`users.confirm${confirm[0].toUpperCase()}${confirm.slice(1)}`, { count: selected.size }) : ''}
        onConfirm={() => confirm && run(confirm)}
        onClose={() => setConfirm(undefined)}
      />
      {userId && <UserPanel key={userId} id={userId} onClose={closePanel} />}
    </>
  );
}
