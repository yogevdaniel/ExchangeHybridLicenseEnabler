// Development only: fictitious sample data in the engine's table format.
import { randomBytes } from 'node:crypto';
import type { DirectoryUser, Reason, UserRecord, UserState } from '../../../shared/types.ts';
import { DEFAULT_SETTINGS } from '../../../shared/settings.ts';
import { toRow } from '../rows.ts';
import type { MemoryTableStore } from './store.ts';

export const MANAGED_GROUP = '11111111-1111-4111-8111-111111111111';
export const sampleId = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
export const mbxGuid = (n: number) => `a1b2c3d4-0000-4000-9000-${String(n).padStart(12, '0')}`;

const HOUR = 3_600_000;

export const REASON_TEXT: Record<string, [string, string]> = {
  NotSynced: ['The user is not synced from on-premises.', 'Only synced hybrid users can be added. Check Entra Connect scoping.'],
  NoUsageLocation: ['UsageLocation is not set.', 'Set the usage location on the user.'],
  NoExchangeGuid: ['ExchangeGuid is empty, so licensing would create a duplicate cloud mailbox.', 'Sync msExchMailboxGuid from on-premises.'],
  CloudMailboxExists: ['An active cloud mailbox already exists.', 'Investigate the existing mailbox before licensing.'],
  PreviousMailbox: ['The user has a previous cloud mailbox marker ({0}).', 'Clear previous mailbox info.'],
  OtherExchangeSource: ['An Exchange plan is already assigned from another source: {0}.', 'Remove the other Exchange plan assignment.'],
  NoSeat: ['No license seat is available for {0}.', 'Free or buy a license seat.'],
  BlockedAfterRemediation: ['A duplicate mailbox was remediated for this user.', 'An Operator must clear the block after fixing the root cause.'],
  AddedOutside: ['The user was added to the group outside this application.', 'Review the mailbox before deciding.'],
  NoBaseline: ['There is no baseline ExchangeGuid for this user.', 'Review the mailbox before deciding.'],
  Hold: ['A hold applies to the mailbox: {0}.', 'Never delete a mailbox on hold. Review with compliance.'],
  UserContent: ['The mailbox contains user content ({0} items).', 'Export or move the content before approving deletion.'],
  Duplicate: ['A new cloud mailbox with a different GUID and no user content was created.', ''],
  ApprovalRequired: ['Remediation mode requires approval.', 'An Admin can approve the deletion in the review queue.'],
};

export function reason(code: string, ...args: string[]): Reason {
  const [message, fix] = REASON_TEXT[code] ?? [code, ''];
  return { code, args, message: args.reduce((m, a, i) => m.replace(`{${i}}`, a), message), fix };
}

export function auditRow(store: MemoryTableStore, at: Date, action: string, target: { id?: string; upn?: string },
  extra: { actor?: string; actorType?: string; result?: string; details?: string; before?: unknown; after?: unknown } = {}) {
  const ticks = String(9999999999999 - at.getTime()).padStart(13, '0');
  const json = (v: unknown) => (v === undefined ? '' : typeof v === 'string' ? v : JSON.stringify(v));
  store.upsert('audit', {
    partitionKey: at.toISOString().slice(0, 7),
    rowKey: `${ticks}-${randomBytes(4).toString('hex')}`,
    timeUtc: at.toISOString(),
    actor: extra.actor ?? 'engine',
    actorType: extra.actorType ?? 'engine',
    action,
    targetId: target.id ?? '',
    targetUpn: target.upn ?? '',
    result: extra.result ?? 'Success',
    details: extra.details ?? '',
    before: json(extra.before),
    after: json(extra.after),
    runId: 'dev-run',
  });
}

export function saveUser(store: MemoryTableStore, user: UserRecord) {
  store.upsert('users', toRow('user', user.id, user, { state: user.state, upn: user.upn }));
}

export function sampleDirectory(): DirectoryUser[] {
  return Array.from({ length: 140 }, (_, i) => {
    const n = i + 1;
    return {
      id: sampleId(n),
      upn: `user${n}@contoso.com`,
      displayName: n % 9 === 5 ? `משתמש לדוגמה ${n}` : `Sample User ${n}`,
      synced: !(n > 100 && n % 11 === 0),
      usageLocation: n > 100 && n % 13 === 0 ? null : 'IL',
    };
  });
}

const PLAN: [UserState, number][] = [
  ['Protected', 14], ['Migrated', 4], ['Added', 6], ['Queued', 12], ['Blocked', 8], ['Duplicate', 1],
  ['Remediating', 2], ['NeedsReview', 4], ['Remediated', 3], ['Kept', 1], ['Removed', 3],
];

const BLOCKS: Reason[][] = [
  [reason('NoExchangeGuid')], [reason('CloudMailboxExists')], [reason('NotSynced'), reason('NoUsageLocation')],
  [reason('NoUsageLocation')], [reason('PreviousMailbox', 'UserMailbox')], [reason('OtherExchangeSource', 'SPE_E3 assigned directly')],
  [reason('NoSeat', 'SPE_E5')], [reason('BlockedAfterRemediation')],
];

export function seed(store: MemoryTableStore, now = new Date()) {
  const ago = (hours: number) => new Date(now.getTime() - hours * HOUR);
  const operator = 'operator@contoso.com';
  const users = sampleDirectory();
  const counts: Record<string, number> = {};
  let n = 0;
  let blockIndex = 0;
  let reviewIndex = 0;

  for (const [state, count] of PLAN) {
    for (let k = 0; k < count; k++) {
      const d = users[n++];
      const queued = ago(24 * 30 - n * 8);
      const user: UserRecord = {
        id: d.id, upn: d.upn, displayName: d.displayName, state, source: 'App', reasons: [], classification: '',
        baselineExchangeGuid: mbxGuid(n), exchangeGuid: mbxGuid(n), recipientType: 'MailUser', evidence: null,
        remediationStep: '', blockReadd: false, approvedBy: '', queuedUtc: queued.toISOString(),
        updatedUtc: ago(n % 30).toISOString(),
      };
      const added = new Date(queued.getTime() + 20 * HOUR);
      const evidence = (items: number, folders: string[], holds: string[] = []) => {
        // These users have a new cloud mailbox whose GUID differs from the baseline.
        user.exchangeGuid = mbxGuid(900 + n);
        return {
          capturedUtc: ago(5 + k).toISOString(), baselineGuid: user.baselineExchangeGuid, currentGuid: user.exchangeGuid,
          itemCount: items + 1, userItems: items, size: items ? '2.4 MB (2,516,582 bytes)' : '0 B (0 bytes)',
          folders, holds, licenseSources: [`SPE_E5 via group ${MANAGED_GROUP}`], migration: null, errors: [],
        };
      };

      auditRow(store, queued, 'Queued', user, { actor: operator, actorType: 'user', before: { state: '' }, after: { state: 'Queued' } });
      if (!['Queued', 'Blocked', 'Removed'].includes(state)) {
        user.addedUtc = added.toISOString();
        user.lastCheckedUtc = ago(1 + (n % 5)).toISOString();
        auditRow(store, added, 'AddedToGroup', user, { after: { state: 'Added', baselineExchangeGuid: user.baselineExchangeGuid } });
      }

      switch (state) {
        case 'Protected':
          user.protectedUtc = new Date(added.getTime() + 72 * HOUR).toISOString();
          auditRow(store, new Date(user.protectedUtc), 'Protected', user, { before: { state: 'Added' }, after: { state: 'Protected' } });
          break;
        case 'Migrated':
          user.classification = 'Migrated';
          user.recipientType = 'UserMailbox';
          auditRow(store, ago(40 + k), 'ClassifiedMigrated', user, { details: 'A migration or move request exists for the user.' });
          break;
        case 'Added':
          user.addedUtc = ago(10 + k * 6).toISOString();
          if (k >= 4) {
            user.source = 'Outside';
            user.baselineExchangeGuid = '';
            user.reasons = [reason('AddedOutside')];
            auditRow(store, ago(10 + k * 6), 'DetectedOutsideAddition', user, { after: { state: 'Added', source: 'Outside' } });
          }
          break;
        case 'Blocked': {
          user.reasons = BLOCKS[blockIndex++ % BLOCKS.length];
          user.blockReadd = user.reasons[0].code === 'BlockedAfterRemediation';
          user.baselineExchangeGuid = '';
          user.exchangeGuid = user.reasons[0].code === 'NoExchangeGuid' ? '' : mbxGuid(n);
          auditRow(store, ago(30 + k * 3), 'PreflightBlocked', user, { details: user.reasons.map((r) => r.message).join(' '), after: { state: 'Blocked' } });
          break;
        }
        case 'Duplicate':
          user.classification = 'Duplicate';
          user.recipientType = 'UserMailbox';
          user.reasons = [reason('Duplicate')];
          user.evidence = evidence(0, []);
          auditRow(store, ago(2), 'ClassifiedDuplicate', user, { details: user.reasons[0].message, after: { state: 'Duplicate', evidence: user.evidence } });
          break;
        case 'Remediating':
          user.classification = 'Duplicate';
          user.remediationStep = k ? 'WaitForMailUser' : 'Delicensing';
          user.evidence = evidence(0, []);
          auditRow(store, ago(3 + k), 'RemediationStarted', user, { after: { mode: 'Auto' } });
          auditRow(store, ago(2.5 + k), 'RemovedFromGroup', user, { before: { member: true }, after: { member: false } });
          break;
        case 'NeedsReview': {
          user.recipientType = 'UserMailbox';
          user.classification = 'Uncertain';
          const variants: [Reason[], ReturnType<typeof evidence>][] = [
            [[reason('UserContent', '14')], evidence(14, ['/Inbox=12', '/Sent Items=2'])],
            [[reason('Hold', 'LitigationHold, OrgRetention:mbx1a2b'), reason('UserContent', '3')], evidence(3, ['/Calendar=3'], ['LitigationHold', 'OrgRetention:mbx1a2b'])],
            [[reason('NoBaseline'), reason('AddedOutside')], evidence(0, [])],
            [[reason('Duplicate'), reason('ApprovalRequired')], evidence(0, [])],
          ];
          const [reasons, ev] = variants[reviewIndex++ % variants.length];
          user.reasons = reasons;
          user.evidence = ev;
          if (reviewIndex === 3) { user.source = 'Outside'; user.baselineExchangeGuid = ''; ev.baselineGuid = ''; }
          if (reviewIndex === 4) user.classification = 'Duplicate';
          auditRow(store, ago(20 - k * 3), `Classified${user.classification}`, user, { details: reasons.map((r) => r.message).join(' '), after: { state: 'NeedsReview', evidence: ev } });
          break;
        }
        case 'Remediated':
          user.remediatedUtc = ago(24 * (k + 2)).toISOString();
          user.blockReadd = true;
          user.reasons = [reason('BlockedAfterRemediation')];
          user.evidence = evidence(0, []);
          user.approvedBy = k === 0 ? 'admin@contoso.com' : '';
          auditRow(store, ago(24 * (k + 2) + 1), 'RemediationStarted', user);
          auditRow(store, ago(24 * (k + 2)), 'Remediated', user, { before: user.evidence, after: { recipientType: 'MailUser', exchangeGuid: user.exchangeGuid } });
          break;
        case 'Kept':
          user.evidence = evidence(52, ['/Inbox=40', '/Contacts=12']);
          auditRow(store, ago(72), 'MailboxKept', user, { actor: 'admin@contoso.com', actorType: 'user', details: 'Cloud mailbox is used by this user.' });
          break;
        case 'Removed':
          auditRow(store, ago(100 + k), 'Dequeued', user, { actor: operator, actorType: 'user', before: { state: 'Queued' }, after: { state: 'Removed' } });
          break;
      }
      counts[state] = (counts[state] ?? 0) + 1;
      saveUser(store, user);
    }
  }

  const settings = {
    ...DEFAULT_SETTINGS, groupId: MANAGED_GROUP, groupName: 'Exchange Licensed Users', skuId: '22222222-2222-4222-8222-222222222222', skuPartNumber: 'SPE_E5',
    // DEV_SETUP=1 shows First Setup, as on a new installation.
    ...(process.env.DEV_SETUP ? {} : { setupCompletedUtc: ago(24 * 40).toISOString(), setupCompletedBy: 'admin@contoso.com' }),
  };
  store.upsert('config', toRow('config', 'settings', settings));
  store.upsert('config', toRow('config', 'status', {
    paused: true,
    pauseReason: '5 new cloud mailboxes appeared within 24 hours (threshold 3).',
    pausedUtc: ago(2).toISOString(),
    alerts: [
      { severity: 'error', code: 'Paused', args: ['5 new cloud mailboxes appeared within 24 hours (threshold 3).'] },
      { severity: 'warning', code: 'NeedsReview', args: [String(counts.NeedsReview)] },
      { severity: 'warning', code: 'AddedOutside', args: ['2'] },
    ],
    counters: { prevented: 17, remediated: counts.Remediated },
    counts,
    lastRunUtc: ago(0.3).toISOString(),
    lastRunAction: 'Scheduled',
    lastRunResult: 'Success',
    nextRunUtc: new Date(now.getTime() + 12 * 60_000).toISOString(),
    lastBatchDate: now.toISOString().slice(0, 10),
    addedToday: 10,
  }));

  auditRow(store, ago(2), 'CircuitBreakerTripped', {}, { details: '5 new cloud mailboxes appeared within 24 hours (threshold 3).' });
  auditRow(store, ago(24 * 40), 'DeploymentInitialized', {}, { actor: 'deployment', actorType: 'system', after: settings });
  auditRow(store, ago(24 * 6), 'SettingsChanged', {}, { actor: 'admin@contoso.com', actorType: 'user', before: { batchSize: 5 }, after: { batchSize: 10 } });
  auditRow(store, ago(24 * 3), 'ApprovalRefused', { upn: 'user49@contoso.com', id: sampleId(49) }, { actor: 'admin@contoso.com', actorType: 'user', result: 'Denied', details: 'A hold applies to the mailbox: LitigationHold.' });
  auditRow(store, ago(24 * 1.5), 'RemediationError', { upn: 'user46@contoso.com', id: sampleId(46) }, { result: 'Failed', details: 'Delicensing: The operation timed out.' });

  for (let i = 44; i >= 0; i--) {
    const day = new Date(now.getTime() - i * 24 * HOUR).toISOString().slice(0, 10);
    const p = 45 - i;
    store.upsert('metrics', toRow('metrics', day, {
      date: day,
      added: Math.round(p * 0.75),
      protected: Math.max(0, Math.round((p - 6) * 0.45)),
      blocked: Math.min(8, Math.round(p / 5)),
      needsReview: i > 20 ? 1 : Math.min(4, Math.round((22 - i) / 5)),
      remediated: i > 10 ? 1 : i > 4 ? 2 : 3,
      prevented: Math.min(17, Math.round(p * 0.4)),
    }));
  }
}
