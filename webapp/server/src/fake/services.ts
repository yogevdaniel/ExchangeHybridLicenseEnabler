// Development only: a fake directory and an Automation job that imitates the engine after a few seconds.
import type { PreflightItem, Status, UserRecord } from '../../../shared/types.ts';
import { createRepo, type StoredRequest } from '../repo.ts';
import { fromRow, toRow } from '../rows.ts';
import type { Directory, Jobs } from '../services.ts';
import { auditRow, MANAGED_GROUP, mbxGuid, reason, sampleDirectory, saveUser } from './data.ts';
import type { MemoryTableStore } from './store.ts';

const match = (value: string, q: string) => value.toLowerCase().startsWith(q.toLowerCase());

export function createFakeDirectory(): Directory {
  const users = sampleDirectory();
  const range = (from: number, to: number) => users.slice(from - 1, to);
  const groups = [
    { id: MANAGED_GROUP, displayName: 'Exchange Licensed Users', description: 'Group managed by this application', members: range(1, 24) },
    { id: '33333333-3333-4333-8333-333333333333', displayName: 'Exchange Hybrid Wave 2', description: 'Next rollout wave', members: range(101, 130) },
    { id: '44444444-4444-4444-8444-444444444444', displayName: 'Finance', description: 'Finance department', members: range(20, 45) },
  ];
  return {
    searchUsers: async (q) => users.filter((u) => match(u.displayName, q) || match(u.upn, q)).slice(0, 25),
    findByUpns: async (list) => {
      const wanted = new Set(list.map((u) => u.toLowerCase()));
      return users.filter((u) => wanted.has(u.upn.toLowerCase()));
    },
    searchGroups: async (q) => groups.filter((g) => match(g.displayName, q)).map(({ members: _, ...g }) => g),
    groupMembers: async (id, cap) => {
      const members = groups.find((g) => g.id === id)?.members ?? [];
      return { items: members.slice(0, cap), truncated: members.length > cap };
    },
  };
}

export function createFakeJobs(store: MemoryTableStore, delayMs = 4000): Jobs {
  const jobs = new Map<string, { started: number; done: boolean }>();
  const repo = createRepo(store);
  const users = sampleDirectory();

  const readStatus = async () => (await repo.getStatus()) as Status & Record<string, unknown>;
  const writeStatus = (status: Status) => store.upsert('config', toRow('config', 'status', status));

  async function save(user: UserRecord, state: UserRecord['state'], action: string, actor: string, details = '') {
    const before = user.state;
    user.state = state;
    user.updatedUtc = new Date().toISOString();
    saveUser(store, user);
    auditRow(store, new Date(), action, user, { actor, actorType: actor === 'engine' ? 'engine' : 'user', details, before: { state: before }, after: { state } });
  }

  function preflight(id: string, existing: UserRecord | null): PreflightItem {
    const d = users.find((u) => u.id === id);
    if (!d) return { id, upn: '', displayName: '', passed: false, reasons: [reason('NotSynced')] };
    const n = Number(id.slice(-12));
    const reasons = [];
    if (existing?.blockReadd) reasons.push(reason('BlockedAfterRemediation'));
    if (!d.synced) reasons.push(reason('NotSynced'));
    if (!d.usageLocation) reasons.push(reason('NoUsageLocation'));
    if (n % 7 === 0) reasons.push(reason('NoExchangeGuid'));
    if (n % 17 === 0) reasons.push(reason('CloudMailboxExists'));
    return {
      id, upn: d.upn, displayName: d.displayName, passed: !reasons.length, reasons,
      exchangeGuid: n % 7 === 0 ? '' : mbxGuid(n), recipientType: n % 17 === 0 ? 'UserMailbox' : 'MailUser',
    };
  }

  async function handle(request: StoredRequest): Promise<unknown> {
    const p = request.payload as { ids?: string[]; id?: string; note?: string } & Record<string, unknown>;
    const actor = request.requestedBy;
    switch (request.type) {
      case 'Preflight': {
        const items = [];
        for (const id of p.ids ?? []) items.push(preflight(id, await repo.getUser(id)));
        auditRow(store, new Date(), 'PreflightPreview', {}, { actor, actorType: 'user', details: `${items.length} user(s), ${items.filter((i) => i.passed).length} passed` });
        return { items };
      }
      case 'Queue': {
        let queued = 0;
        const skipped: string[] = [];
        for (const id of p.ids ?? []) {
          const record = await repo.getUser(id);
          const d = users.find((u) => u.id === id);
          if (record && (record.blockReadd || !['Blocked', 'Removed', 'Queued'].includes(record.state))) skipped.push(record.upn);
          else if (!record && !d) skipped.push(id);
          else {
            const user: UserRecord = record ?? { id, upn: d!.upn, displayName: d!.displayName, state: 'Removed', source: 'App', reasons: [] };
            user.queuedUtc = new Date().toISOString();
            user.reasons = [];
            await save(user, 'Queued', 'Queued', actor);
            queued++;
          }
        }
        return { queued, skipped };
      }
      case 'Dequeue':
      case 'ClearBlock':
      case 'Recheck': {
        for (const id of p.ids ?? []) {
          const user = await repo.getUser(id);
          if (!user) continue;
          if (request.type === 'Dequeue' && ['Queued', 'Blocked'].includes(user.state)) await save(user, 'Removed', 'Dequeued', actor);
          if (request.type === 'ClearBlock' && ['Remediated', 'Blocked'].includes(user.state)) {
            user.blockReadd = false;
            user.reasons = [];
            await save(user, 'Removed', 'BlockCleared', actor);
          }
          if (request.type === 'Recheck') {
            user.lastCheckedUtc = new Date().toISOString();
            saveUser(store, user);
          }
        }
        return { ok: true };
      }
      case 'Approve': {
        const user = await repo.getUser(String(p.id));
        if (!user || !['NeedsReview', 'Duplicate'].includes(user.state)) throw new Error('The user is not waiting for review.');
        if (user.evidence?.holds.length) throw new Error(`Deletion refused: A hold applies to the mailbox: ${user.evidence.holds.join(', ')}.`);
        user.approvedBy = actor;
        user.remediationStep = 'Delicensing';
        await save(user, 'Remediating', 'DeletionApproved', actor, `Confirmed by typing ${user.upn}`);
        return { ok: true };
      }
      case 'Reject': {
        const user = await repo.getUser(String(p.id));
        if (!user || !['NeedsReview', 'Duplicate'].includes(user.state)) throw new Error('The user is not waiting for review.');
        await save(user, 'Kept', 'MailboxKept', actor, p.note ?? '');
        return { ok: true };
      }
      case 'Reopen': {
        const user = await repo.getUser(String(p.id));
        if (!user || user.state !== 'Kept') throw new Error('The mailbox is not marked as kept.');
        await save(user, 'NeedsReview', 'ReturnedToReview', actor);
        return { ok: true };
      }
      case 'Settings': {
        const { previous, ...changes } = p;
        store.upsert('config', toRow('config', 'settings', { ...(await repo.getSettings()), ...changes }));
        auditRow(store, new Date(), 'SettingsChanged', {}, { actor, actorType: 'user', before: previous, after: p });
        return { ok: true };
      }
      case 'CompleteSetup': {
        const current = await repo.getSettings();
        if (current.setupCompletedUtc) throw new Error('First Setup is already completed.');
        store.upsert('config', toRow('config', 'settings', { ...current, ...p, setupCompletedUtc: new Date().toISOString(), setupCompletedBy: actor }));
        auditRow(store, new Date(), 'SetupCompleted', {}, { actor, actorType: 'user', after: p });
        return { ok: true };
      }
      case 'Resume': {
        const status = await readStatus();
        status.paused = false;
        status.pauseReason = '';
        status.alerts = status.alerts.filter((a) => a.code !== 'Paused');
        writeStatus(status);
        auditRow(store, new Date(), 'CircuitBreakerReset', {}, { actor, actorType: 'user', after: { paused: false } });
        return { ok: true };
      }
      default:
        throw new Error(`Unknown request type ${request.type}.`);
    }
  }

  async function run(action: string) {
    const rows = await store.list('requests', { partitionKey: 'req', equals: { status: 'Pending' } });
    for (const row of rows) {
      const request = fromRow<StoredRequest>(row)!;
      let result: unknown;
      let outcome: 'Done' | 'Failed' = 'Done';
      try {
        result = await handle(request);
      } catch (error) {
        result = { error: (error as Error).message };
        outcome = 'Failed';
        auditRow(store, new Date(), `Request${request.type}`, {}, { actor: request.requestedBy, actorType: 'user', result: 'Failed', details: (error as Error).message });
      }
      store.upsert('requests', toRow('req', row.rowKey, { ...request, status: outcome, completedUtc: new Date().toISOString(), result }, { status: outcome }));
    }

    if (action === 'AddBatch') {
      const settings = await repo.getSettings();
      const queued = (await repo.listUsers()).filter((u) => u.state === 'Queued').slice(0, Math.min(3, settings.batchSize));
      for (const user of queued) {
        user.addedUtc = new Date().toISOString();
        await save(user, 'Added', 'AddedToGroup', 'engine');
      }
    }

    const status = await readStatus();
    status.lastRunUtc = new Date().toISOString();
    status.lastRunAction = action;
    status.lastRunResult = 'Success';
    const review = (await repo.listUsers()).filter((u) => u.state === 'NeedsReview').length;
    status.alerts = status.alerts.filter((a) => a.code !== 'NeedsReview');
    if (review) status.alerts.push({ severity: 'warning', code: 'NeedsReview', args: [String(review)] });
    writeStatus(status);
  }

  return {
    async start(jobName, parameters) {
      const job = { started: Date.now(), done: false };
      jobs.set(jobName, job);
      setTimeout(() => {
        run(parameters.Action ?? 'ProcessRequests')
          .catch((error) => console.error('Fake job failed:', error))
          .finally(() => { job.done = true; });
      }, delayMs).unref();
    },
    async status(jobName) {
      const job = jobs.get(jobName);
      if (!job) return null;
      if (job.done) return 'Completed';
      return Date.now() - job.started < 800 ? 'New' : 'Running';
    },
  };
}
