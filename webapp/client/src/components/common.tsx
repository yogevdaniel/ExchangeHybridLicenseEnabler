import { Fragment, type ReactNode } from 'react';
import {
  Badge, Button, Dialog, DialogActions, DialogBody, DialogContent, DialogSurface, DialogTitle,
  MessageBar, MessageBarActions, MessageBarBody, MessageBarTitle, Skeleton, SkeletonItem, Text, Tooltip,
} from '@fluentui/react-components';
import {
  ArrowClockwise20Regular, ChevronLeft20Regular, ChevronRight20Regular, DocumentSearchRegular, Lightbulb16Regular,
} from '@fluentui/react-icons';
import type { Reason, Role, UserState } from '../../../shared/types.ts';
import { ApiError, useCan } from '../api.ts';
import { useI18n } from '../prefs.tsx';

export const Ltr = ({ children, className }: { children: ReactNode; className?: string }) =>
  <bdi dir="ltr" className={className}>{children}</bdi>;

/** Translated text with React nodes in place of {placeholders}. */
export function Rich({ text, values }: { text: string; values: Record<string, ReactNode> }) {
  return <>{text.split(/(\{\w+\})/).map((part, i) => {
    const name = /^\{(\w+)\}$/.exec(part)?.[1];
    return <Fragment key={i}>{name && name in values ? values[name] : part}</Fragment>;
  })}</>;
}

export function PageHeader({ title, subtitle, actions, onRefresh }:
  { title: string; subtitle?: string; actions?: ReactNode; onRefresh?: () => void }) {
  const { t } = useI18n();
  return (
    <div className="page-header">
      <div>
        <h1>{title}</h1>
        {subtitle && <p className="muted">{subtitle}</p>}
      </div>
      <div className="page-actions no-print">
        {actions}
        {onRefresh && (
          <Button icon={<ArrowClockwise20Regular />} appearance="subtle" onClick={onRefresh}>{t('common.refresh')}</Button>
        )}
      </div>
    </div>
  );
}

export function Section({ title, actions, children, className }:
  { title?: string; actions?: ReactNode; children: ReactNode; className?: string }) {
  return (
    <section className={`card ${className ?? ''}`} aria-label={title}>
      {(title || actions) && (
        <div className="card-header">
          {title && <h2>{title}</h2>}
          {actions && <div className="row no-print">{actions}</div>}
        </div>
      )}
      {children}
    </section>
  );
}

const STATE_COLOR: Record<UserState, 'success' | 'informative' | 'warning' | 'danger' | 'brand' | 'important' | 'subtle'> = {
  Queued: 'informative', Blocked: 'danger', Added: 'brand', Protected: 'success', Migrated: 'success',
  Duplicate: 'danger', Remediating: 'warning', NeedsReview: 'warning', Remediated: 'important',
  Kept: 'subtle', Removed: 'subtle',
};

export function StateBadge({ state }: { state: UserState }) {
  const { t } = useI18n();
  return <Badge appearance="tint" color={STATE_COLOR[state] ?? 'informative'}>{t(`states.${state}`, undefined, state)}</Badge>;
}

export function ResultBadge({ result }: { result?: string }) {
  const { t } = useI18n();
  if (!result) return <>{t('common.notAvailable')}</>;
  const color = result === 'Success' ? 'success' : result === 'Failed' ? 'danger' : 'warning';
  return <Badge appearance="tint" color={color}>{t(`results.${result}`, undefined, result)}</Badge>;
}

export function ReasonList({ reasons }: { reasons: Reason[] }) {
  const { t, reason } = useI18n();
  if (!reasons.length) return <Text className="muted">{t('user.noReasons')}</Text>;
  return (
    <ul className="reasons">
      {reasons.map((r, i) => {
        const text = reason(r);
        return (
          <li key={`${r.code}-${i}`}>
            <span className="reason-message">{text.message}</span>
            {text.fix && (
              <span className="reason-fix">
                <Lightbulb16Regular aria-hidden />
                <span><span className="visually-hidden">{t('reason.fix')}: </span>{text.fix}</span>
              </span>
            )}
          </li>
        );
      })}
    </ul>
  );
}

export function EmptyState({ title, body, action }: { title: string; body?: string; action?: ReactNode }) {
  return (
    <div className="empty">
      <DocumentSearchRegular aria-hidden />
      <strong>{title}</strong>
      {body && <p className="muted">{body}</p>}
      {action}
    </div>
  );
}

export function ErrorState({ error, onRetry }: { error: unknown; onRetry?: () => void }) {
  const { t } = useI18n();
  const code = error instanceof ApiError ? error.code : 'internal';
  return (
    <MessageBar intent="error" layout="multiline">
      <MessageBarBody>
        <MessageBarTitle>{t('common.errorTitle')}</MessageBarTitle>
        {t(`errors.${code}`, undefined, t('errors.internal'))}
      </MessageBarBody>
      {onRetry && <MessageBarActions><Button onClick={onRetry}>{t('common.retry')}</Button></MessageBarActions>}
    </MessageBar>
  );
}

export function LoadingBlock({ rows = 4 }: { rows?: number }) {
  const { t } = useI18n();
  return (
    <Skeleton aria-label={t('app.loading')} className="skeleton">
      {Array.from({ length: rows }, (_, i) => <SkeletonItem key={i} size={24} />)}
    </Skeleton>
  );
}

/** Buttons the current role can't use stay visible but disabled, with the reason as a tooltip. */
export function RoleButton({ role, disabled, children, ...props }:
  { role: Role; disabled?: boolean; children: ReactNode } & Omit<React.ComponentProps<typeof Button>, 'role'>) {
  const can = useCan();
  const { t } = useI18n();
  const allowed = can(role);
  const button = (
    <Button {...(props as React.ComponentProps<typeof Button>)} disabled={!allowed || disabled} disabledFocusable={!allowed}>
      {children}
    </Button>
  );
  if (allowed) return button;
  const hint = t(role === 'Admin' ? 'common.requiresAdmin' : 'common.requiresOperator');
  return <Tooltip content={hint} relationship="description">{button}</Tooltip>;
}

export function ConfirmDialog({ open, title, body, confirmLabel, onConfirm, onClose, disabled, children }: {
  open: boolean; title: string; body?: ReactNode; confirmLabel?: string; onConfirm: () => void; onClose: () => void;
  disabled?: boolean; children?: ReactNode;
}) {
  const { t } = useI18n();
  return (
    <Dialog open={open} onOpenChange={(_, data) => !data.open && onClose()}>
      <DialogSurface>
        <form onSubmit={(e) => { e.preventDefault(); if (!disabled) { onConfirm(); onClose(); } }}>
          <DialogBody>
            <DialogTitle>{title}</DialogTitle>
            <DialogContent>
              {body && <p>{body}</p>}
              {children}
            </DialogContent>
            <DialogActions>
              <Button onClick={onClose}>{t('common.cancel')}</Button>
              <Button type="submit" appearance="primary" disabled={disabled}>{confirmLabel ?? t('common.confirm')}</Button>
            </DialogActions>
          </DialogBody>
        </form>
      </DialogSurface>
    </Dialog>
  );
}

export function Pagination({ page, pageSize, total, onPage }:
  { page: number; pageSize: number; total: number; onPage: (page: number) => void }) {
  const { t, number, rtl } = useI18n();
  const pages = Math.max(1, Math.ceil(total / pageSize));
  return (
    <nav className="pagination no-print" aria-label={t('common.pageOf', { page, pages })}>
      <span className="muted">{t('common.totalItems', { count: number(total) })}</span>
      <Button icon={rtl ? <ChevronRight20Regular /> : <ChevronLeft20Regular />} disabled={page <= 1} onClick={() => onPage(page - 1)}>
        {t('common.previous')}
      </Button>
      <span aria-live="polite">{t('common.pageOf', { page: number(page), pages: number(pages) })}</span>
      <Button icon={rtl ? <ChevronLeft20Regular /> : <ChevronRight20Regular />} iconPosition="after" disabled={page >= pages}
        onClick={() => onPage(page + 1)}>
        {t('common.next')}
      </Button>
    </nav>
  );
}

/** Keyboard-scrollable wrapper so wide tables reflow on small screens. */
export function TableScroll({ label, children }: { label: string; children: ReactNode }) {
  return <div className="table-scroll" role="region" aria-label={label} tabIndex={0}>{children}</div>;
}
