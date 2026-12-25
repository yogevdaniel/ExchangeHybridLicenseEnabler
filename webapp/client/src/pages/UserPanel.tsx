import { Button, DrawerBody, DrawerHeader, DrawerHeaderTitle, OverlayDrawer } from '@fluentui/react-components';
import { ArrowSync20Regular, Dismiss20Regular, LockOpen20Regular } from '@fluentui/react-icons';
import type { AuditEntry, UserRecord } from '../../../shared/types.ts';
import { useApp, useQuery } from '../api.ts';
import { ErrorState, LoadingBlock, Ltr, ReasonList, ResultBadge, RoleButton, StateBadge } from '../components/common.tsx';
import { Evidence } from '../components/Evidence.tsx';
import { useI18n, useMediaQuery } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';
import { RouterLink } from '../router.tsx';

export function UserPanel({ id, onClose }: { id: string; onClose: () => void }) {
  const { t } = useI18n();
  const { data, error, reload } = useQuery<{ user: UserRecord; timeline: AuditEntry[] }>(`/users/${encodeURIComponent(id)}`);
  const narrow = useMediaQuery('(max-width: 640px)');

  return (
    <OverlayDrawer position="end" size={narrow ? 'full' : 'medium'} open onOpenChange={(_, d) => !d.open && onClose()}>
      <DrawerHeader>
        <DrawerHeaderTitle action={<Button appearance="subtle" icon={<Dismiss20Regular />} aria-label={t('common.close')} onClick={onClose} />}>
          {data ? <bdi>{data.user.displayName}</bdi> : t('user.details')}
        </DrawerHeaderTitle>
      </DrawerHeader>
      <DrawerBody>
        {error && <ErrorState error={error} onRetry={reload} />}
        {!data ? !error && <LoadingBlock rows={8} /> : <Details user={data.user} timeline={data.timeline} />}
      </DrawerBody>
    </OverlayDrawer>
  );
}

function Details({ user, timeline }: { user: UserRecord; timeline: AuditEntry[] }) {
  const { t, dateTime } = useI18n();
  const { api } = useApp();
  const { submit } = useRequests();
  const na = t('common.notAvailable');
  const guid = (g?: string) => (g ? <Ltr className="mono">{g}</Ltr> : na);
  const action = (name: 'recheck' | 'clearBlock' | 'dequeue') =>
    void submit(name, () => api.post('/users/actions', { action: name, ids: [user.id] }));

  return (
    <div className="stack">
      <div className="row">
        <StateBadge state={user.state} />
        <Ltr className="muted">{user.upn}</Ltr>
      </div>
      <div className="row">
        <RoleButton role="Operator" icon={<ArrowSync20Regular />} onClick={() => action('recheck')}>{t('users.recheck')}</RoleButton>
        {['Blocked', 'Remediated'].includes(user.state) && (
          <RoleButton role="Operator" icon={<LockOpen20Regular />} onClick={() => action('clearBlock')}>{t('users.clearBlock')}</RoleButton>
        )}
        {['Queued', 'Blocked'].includes(user.state) && (
          <RoleButton role="Operator" onClick={() => action('dequeue')}>{t('users.dequeue')}</RoleButton>
        )}
        {user.state === 'Kept' && (
          <RoleButton role="Admin" onClick={() => void submit('reopen', () => api.post(`/review/${user.id}/reopen`))}>{t('user.reopen')}</RoleButton>
        )}
        {(user.state === 'NeedsReview' || (user.state === 'Duplicate' && !user.approvedBy)) && <RouterLink to="/review">{t('user.goReview')}</RouterLink>}
      </div>

      <h3>{t('user.reasons')}</h3>
      <ReasonList reasons={user.reasons} />

      <h3>{t('user.overview')}</h3>
      <dl className="facts">
        <dt>{t('user.source')}</dt><dd>{t(`sources.${user.source}`)}</dd>
        <dt>{t('user.recipientType')}</dt><dd>{user.recipientType ? <Ltr>{user.recipientType}</Ltr> : na}</dd>
        <dt>{t('user.exchangeGuid')}</dt><dd>{guid(user.exchangeGuid)}</dd>
        <dt>{t('user.baselineGuid')}</dt><dd>{guid(user.baselineExchangeGuid)}</dd>
        {user.classification && <><dt>{t('user.classification')}</dt><dd>{t(`classification.${user.classification}`)}</dd></>}
        {user.remediationStep && <><dt>{t('user.step')}</dt><dd>{t(`steps.${user.remediationStep}`, undefined, user.remediationStep)}</dd></>}
        <dt>{t('user.blockReadd')}</dt><dd>{user.blockReadd ? t('common.yes') : t('common.no')}</dd>
        {user.approvedBy && <><dt>{t('user.approvedBy')}</dt><dd><Ltr>{user.approvedBy}</Ltr></dd></>}
        <dt>{t('user.queued')}</dt><dd>{dateTime(user.queuedUtc)}</dd>
        <dt>{t('user.added')}</dt><dd>{dateTime(user.addedUtc)}</dd>
        {user.protectedUtc && <><dt>{t('user.protectedAt')}</dt><dd>{dateTime(user.protectedUtc)}</dd></>}
        {user.remediatedUtc && <><dt>{t('user.remediated')}</dt><dd>{dateTime(user.remediatedUtc)}</dd></>}
        <dt>{t('user.lastChecked')}</dt><dd>{dateTime(user.lastCheckedUtc)}</dd>
      </dl>

      {user.evidence && <><h3>{t('user.evidence')}</h3><Evidence evidence={user.evidence} /></>}

      <h3>{t('user.timeline')}</h3>
      {timeline.length ? (
        <ol className="timeline">
          {timeline.map((e) => (
            <li key={e.id}>
              <div className="row">
                <strong>{t(`audit.${e.action}`, undefined, e.action)}</strong>
                {e.result !== 'Success' && <ResultBadge result={e.result} />}
              </div>
              <div className="small muted">
                {dateTime(e.timeUtc)} · {e.actorType === 'user' ? <Ltr>{e.actor}</Ltr> : t(`actorTypes.${e.actorType}`, undefined, e.actor)}
              </div>
              {e.details && <div className="small"><bdi>{e.details}</bdi></div>}
            </li>
          ))}
        </ol>
      ) : <p className="muted">{t('user.noTimeline')}</p>}
    </div>
  );
}
