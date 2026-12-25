import { useState } from 'react';
import {
  Button, Dialog, DialogActions, DialogBody, DialogContent, DialogSurface, DialogTitle, Field, Input, MessageBar,
  MessageBarBody, Textarea,
} from '@fluentui/react-components';
import { Delete20Regular, Mail20Regular } from '@fluentui/react-icons';
import type { UserRecord } from '../../../shared/types.ts';
import { useApp, useCan, useQuery } from '../api.ts';
import { ConfirmDialog, EmptyState, ErrorState, LoadingBlock, Ltr, PageHeader, ReasonList, Rich, RoleButton, Section, StateBadge } from '../components/common.tsx';
import { Evidence } from '../components/Evidence.tsx';
import { useI18n } from '../prefs.tsx';
import { useRequests } from '../requests.tsx';
import { RouterLink } from '../router.tsx';

// Bidi control characters can sneak in when copying from right-to-left text.
const BIDI = /[\u200E\u200F\u202A-\u202E\u2066-\u2069]/g;
const isProtected = (u: UserRecord) =>
  !!u.evidence?.holds.length || !!u.evidence?.migration || u.reasons.some((r) => ['Hold', 'MigrationExists', 'GuidMatchesBaseline'].includes(r.code));

export default function ReviewPage() {
  const { data, error, loading, reload } = useQuery<{ items: UserRecord[] }>('/review');
  const { t } = useI18n();
  const can = useCan();
  const { api } = useApp();
  const { submit } = useRequests();
  const [approving, setApproving] = useState<UserRecord>();
  const [keeping, setKeeping] = useState<UserRecord>();
  const [note, setNote] = useState('');
  const [pending, setPending] = useState<Set<string>>(new Set());

  const send = async (user: UserRecord, name: 'approve' | 'reject', body: object) => {
    setPending((p) => new Set(p).add(user.id));
    await submit(name, () => api.post(`/review/${user.id}/${name}`, body));
    setPending((p) => { const next = new Set(p); next.delete(user.id); return next; });
  };

  return (
    <>
      <PageHeader title={t('review.title')} subtitle={t('review.subtitle')} onRefresh={reload} />
      {error && <ErrorState error={error} onRetry={reload} />}
      {!can('Admin') && <MessageBar intent="info"><MessageBarBody>{t('common.requiresAdmin')}</MessageBarBody></MessageBar>}
      {!data ? loading && <Section><LoadingBlock rows={6} /></Section> : data.items.length === 0 ? (
        <Section><EmptyState title={t('review.empty')} body={t('review.emptyBody')} /></Section>
      ) : (
        <div className="review-grid">
          {data.items.map((u) => (
            <article key={u.id} className="card review-card" aria-labelledby={`review-${u.id}`}>
              <div>
                <div className="row">
                  <h2 id={`review-${u.id}`}><RouterLink to={`/users/${u.id}`}><bdi>{u.displayName}</bdi></RouterLink></h2>
                  <StateBadge state={u.state} />
                </div>
                <Ltr className="muted small">{u.upn}</Ltr>
              </div>
              <ReasonList reasons={u.reasons} />
              {u.evidence && <><h3>{t('review.evidence')}</h3><Evidence evidence={u.evidence} /></>}
              <div className="card-actions">
                <RoleButton role="Admin" appearance="primary" icon={<Delete20Regular />} disabled={pending.has(u.id)} onClick={() => setApproving(u)}>
                  {t('review.approve')}
                </RoleButton>
                <RoleButton role="Admin" icon={<Mail20Regular />} disabled={pending.has(u.id)} onClick={() => { setNote(''); setKeeping(u); }}>
                  {t('review.keep')}
                </RoleButton>
                {pending.has(u.id) && <span role="status" className="muted small">{t('review.pending')}</span>}
              </div>
            </article>
          ))}
        </div>
      )}

      {approving && <ApproveDialog user={approving} onClose={() => setApproving(undefined)}
        onApprove={(confirmUpn) => void send(approving, 'approve', {
          confirmUpn,
          ...(approving.evidence && {
            evidence: {
              currentGuid: approving.evidence.currentGuid,
              userItems: approving.evidence.userItems ?? 0,
              capturedUtc: approving.evidence.capturedUtc,
            },
          }),
        })} />}

      <ConfirmDialog open={!!keeping} title={t('review.keepTitle')} body={t('review.keepBody')} confirmLabel={t('review.keep')}
        onConfirm={() => keeping && void send(keeping, 'reject', { note })} onClose={() => setKeeping(undefined)}>
        {keeping && <p><Ltr>{keeping.upn}</Ltr></p>}
        <Field label={t('review.note')}>
          <Textarea value={note} maxLength={1000} onChange={(_, d) => setNote(d.value)} />
        </Field>
      </ConfirmDialog>
    </>
  );
}

function ApproveDialog({ user, onClose, onApprove }: { user: UserRecord; onClose: () => void; onApprove: (upn: string) => void }) {
  const { t } = useI18n();
  const [typed, setTyped] = useState('');
  const value = typed.replace(BIDI, '');
  const matches = value === user.upn;
  return (
    <Dialog open onOpenChange={(_, d) => !d.open && onClose()}>
      <DialogSurface>
        <form onSubmit={(e) => { e.preventDefault(); if (matches) { onApprove(value); onClose(); } }}>
          <DialogBody>
            <DialogTitle>{t('review.approveTitle')}</DialogTitle>
            <DialogContent className="stack">
              <p>{t('review.approveBody')}</p>
              {isProtected(user) && (
                <MessageBar intent="warning" layout="multiline"><MessageBarBody>{t('review.holdWarning')}</MessageBarBody></MessageBar>
              )}
              <Field
                label={{ children: <Rich text={t('review.typeUpn')} values={{ upn: <Ltr><strong>{user.upn}</strong></Ltr> }} /> }}
                validationState={typed && !matches ? 'warning' : 'none'}
                validationMessage={typed && !matches ? t('review.upnNoMatch') : undefined}
              >
                <Input dir="ltr" value={typed} onChange={(_, d) => setTyped(d.value)} autoComplete="off" spellCheck={false} />
              </Field>
            </DialogContent>
            <DialogActions>
              <Button onClick={onClose}>{t('common.cancel')}</Button>
              <Button type="submit" appearance="primary" disabled={!matches}>{t('review.approve')}</Button>
            </DialogActions>
          </DialogBody>
        </form>
      </DialogSurface>
    </Dialog>
  );
}
