import { randomBytes, randomUUID } from 'node:crypto';
import { Router, type Request, type Response } from 'express';
import {
  RUN_ACTIONS, STATES, USER_ACTIONS,
  type ActivityPage, type Candidate, type Dashboard, type DirectoryUser, type Me, type Page,
  type Reports, type RequestView, type Role, type Settings, type Submitted, type UserRecord, type UserState,
} from '../../shared/types.ts';
import { EDITABLE_KEYS, validateSettings, type EditableKey } from '../../shared/settings.ts';
import { atLeast, highestRole, type Principal, type VerifyToken } from './auth.ts';
import { AUDIT_CAP, type Repo, type StoredRequest } from './repo.ts';
import type { Directory, Jobs } from './services.ts';
import { HttpError, rateLimit } from './security.ts';
import { guid, ids, intInRange, oneOf, query, REQUEST_ID, text, upns, wholeNumber } from './validate.ts';

export interface ApiDeps {
  verifyToken: VerifyToken;
  repo: Repo;
  jobs: Jobs;
  directory: Directory;
  now: () => Date;
  alertsConfigured: boolean;
}

type User = Principal & { role: Role };
type Locals = { user: User };

const GROUP_MEMBER_CAP = 1000;
const SORT_KEYS = ['upn', 'displayName', 'state', 'updatedUtc', 'addedUtc', 'lastCheckedUtc'] as const;
const REQUEST_TYPES = { dequeue: 'Dequeue', clearBlock: 'ClearBlock', recheck: 'Recheck' } as const;
const REPORT_ROWS = 500;
const REMEDIATION_ACTIONS = ['Remediated', 'RemediationStopped', 'RemediationError', 'DeletionApproved', 'ApprovalRefused', 'MailboxKept', 'ReturnedToReview'];

/** As in the engine: a duplicate nobody approved yet can be decided in every mode. */
const isReviewable = (u: UserRecord) => u.state === 'NeedsReview' || (u.state === 'Duplicate' && !u.approvedBy);

export function requestRowKey(now: Date): string {
  return `${now.toISOString().replace(/\D/g, '').slice(0, 17)}-${randomBytes(4).toString('hex')}`;
}

const user = (res: Response) => (res.locals as Locals).user;

function requireRole(role: Role) {
  return (_req: Request, res: Response, next: (err?: unknown) => void) =>
    next(atLeast(user(res).role, role) ? undefined : new HttpError(403, 'forbidden', `Requires the ${role} role`));
}

export function createApiRouter({ verifyToken, repo, jobs, directory, now, alertsConfigured }: ApiDeps): Router {
  const api = Router();

  api.use(async (req, res, next) => {
    const match = /^Bearer (.+)$/.exec(req.headers.authorization ?? '');
    if (!match) return next(new HttpError(401, 'unauthorized', 'Missing token'));
    let principal: Principal;
    try {
      principal = await verifyToken(match[1]);
    } catch {
      return next(new HttpError(401, 'unauthorized', 'Invalid token'));
    }
    const role = highestRole(principal.roles);
    if (!role) return next(new HttpError(403, 'noAccess', 'No application role is assigned'));
    (res.locals as Locals).user = { ...principal, role };
    next();
  });

  const writeLimit = rateLimit(60, (_req, res) => user(res).oid);
  api.use((req, res, next) => (req.method === 'GET' ? next() : writeLimit(req, res, next)));

  async function startJob(jobName: string, parameters: Record<string, string>): Promise<boolean> {
    try {
      await jobs.start(jobName, parameters);
      return true;
    } catch (error) {
      console.error('Could not start the runbook job:', (error as Error).message);
      return false;
    }
  }

  /** Writes a request row for the engine and starts the runbook to process it. */
  async function submit(res: Response, type: string, payload: Record<string, unknown>) {
    const u = user(res);
    const jobName = randomUUID();
    const created = now();
    const requestId = requestRowKey(created);
    const request: StoredRequest = {
      type, payload, requestedBy: u.upn, requestedById: u.oid,
      requestedByRole: u.role === 'Admin' ? 'Admin' : 'Operator',
      status: 'Pending', createdUtc: created.toISOString(), jobName,
    };
    await repo.insertRequest(requestId, request);
    // If the job cannot start, the next scheduled run still processes the request.
    const jobStarted = await startJob(jobName, { Action: 'ProcessRequests' });
    res.status(202).json({ requestId, jobName, jobStarted } satisfies Submitted);
  }

  async function withStates(users: DirectoryUser[]): Promise<Candidate[]> {
    const known = new Map((await repo.listUsers()).map((u) => [u.id.toLowerCase(), u]));
    return users.map((d) => {
      const record = known.get(d.id.toLowerCase());
      return { ...d, state: record?.state ?? null, blocked: !!record?.blockReadd };
    });
  }

  /** The engine enforces this too; refusing here gives a clear answer at once. */
  const requireSetup = async () => {
    if (!(await repo.getSettings()).setupCompletedUtc) throw new HttpError(409, 'setupRequired', 'First Setup is not completed');
  };

  api.get('/me', async (_req, res) => {
    const { oid, upn, name, role } = user(res);
    const setupCompleted = !!(await repo.getSettings()).setupCompletedUtc;
    res.json({ oid, upn, name, role, setupCompleted } satisfies Me);
  });

  api.get('/dashboard', async (_req, res) => {
    const [users, status, settings, recent] = await Promise.all([
      repo.listUsers(), repo.getStatus(), repo.getSettings(), repo.listAudit({ limit: 10 }),
    ]);
    const counts: Dashboard['counts'] = {};
    for (const u of users) counts[u.state] = (counts[u.state] ?? 0) + 1;
    const n = (s: UserState) => counts[s] ?? 0;
    res.json({
      counts,
      counters: status.counters,
      progress: {
        queued: n('Queued'),
        added: n('Added'),
        protected: n('Protected') + n('Migrated'),
        total: users.length - n('Removed'),
      },
      paused: status.paused,
      pauseReason: status.pauseReason,
      pausedUtc: status.pausedUtc,
      alerts: status.alerts,
      lastRunUtc: status.lastRunUtc,
      lastRunAction: status.lastRunAction,
      lastRunResult: status.lastRunResult,
      nextRunUtc: status.nextRunUtc,
      stale: !(now().getTime() - Date.parse(status.lastRunUtc ?? '') <= 3 * settings.monitorIntervalMinutes * 60_000),
      alertsConfigured,
      mode: settings.mode,
      recent,
    } satisfies Dashboard);
  });

  api.get('/users', async (req, res) => {
    const search = query(req.query.search).trim().toLowerCase();
    const state = query(req.query.state);
    if (state && !STATES.includes(state as UserState)) throw new HttpError(400, 'invalidInput', 'Invalid state');
    const sort = oneOf(query(req.query.sort) || 'upn', SORT_KEYS, 'sort');
    const dir = query(req.query.dir) === 'desc' ? -1 : 1;
    const pageSize = intInRange(req.query.pageSize, 25, 1, 200);
    const page = intInRange(req.query.page, 1, 1, 100000);
    const source = query(req.query.source);
    let users = await repo.listUsers();
    if (state) users = users.filter((u) => u.state === state);
    if (source) users = users.filter((u) => u.source === source);
    if (search) users = users.filter((u) => u.upn.toLowerCase().includes(search) || u.displayName.toLowerCase().includes(search));
    users.sort((a, b) => dir * String(a[sort] ?? '').localeCompare(String(b[sort] ?? ''), undefined, { sensitivity: 'base' })
      || a.upn.localeCompare(b.upn));
    const items = users.slice((page - 1) * pageSize, page * pageSize).map(({ evidence: _, ...u }) => u as UserRecord);
    res.json({ items, total: users.length, page, pageSize } satisfies Page<UserRecord>);
  });

  api.get('/users/:id', async (req, res) => {
    const id = guid(req.params.id);
    const record = await repo.getUser(id);
    if (!record) throw new HttpError(404, 'notFound', 'User not found');
    res.json({ user: record, timeline: await repo.listAudit({ equals: { targetId: record.id }, limit: 500 }) });
  });

  api.get('/review', async (_req, res) => {
    const items = (await repo.listUsers())
      .filter(isReviewable)
      .sort((a, b) => String(b.updatedUtc ?? '').localeCompare(String(a.updatedUtc ?? '')));
    res.json({ items });
  });

  api.post('/users/actions', requireRole('Operator'), async (req, res) => {
    const action = oneOf(req.body?.action, USER_ACTIONS, 'action');
    await submit(res, REQUEST_TYPES[action], { ids: ids(req.body?.ids) });
  });

  api.get('/candidates/search', requireRole('Operator'), async (req, res) => {
    const q = text(query(req.query.q).trim(), 'q', 100, 2);
    res.json({ items: await withStates(await directory.searchUsers(q)) });
  });

  api.get('/groups/search', requireRole('Operator'), async (req, res) => {
    const q = text(query(req.query.q).trim(), 'q', 100, 2);
    res.json({ items: await directory.searchGroups(q) });
  });

  api.get('/groups/:id/members', requireRole('Operator'), async (req, res) => {
    const { items, truncated } = await directory.groupMembers(guid(req.params.id), GROUP_MEMBER_CAP);
    res.json({ items: await withStates(items), truncated });
  });

  api.post('/candidates/resolve', requireRole('Operator'), async (req, res) => {
    const requested = upns(req.body?.upns);
    const found = await directory.findByUpns(requested);
    const seen = new Set(found.map((u) => u.upn.toLowerCase()));
    res.json({ items: await withStates(found), unknown: requested.filter((u) => !seen.has(u.toLowerCase())) });
  });

  api.post('/rollout/preflight', requireRole('Operator'), async (req, res) => {
    await submit(res, 'Preflight', { ids: ids(req.body?.ids) });
  });

  api.post('/rollout/queue', requireRole('Operator'), async (req, res) => {
    await requireSetup();
    await submit(res, 'Queue', { ids: ids(req.body?.ids) });
  });

  api.get('/requests/:id', async (req, res) => {
    const id = String(req.params.id);
    if (!REQUEST_ID.test(id)) throw new HttpError(400, 'invalidInput', 'Invalid request id');
    const request = await repo.getRequest(id);
    if (!request) throw new HttpError(404, 'notFound', 'Request not found');
    let jobStatus: string | null = null;
    if (request.status === 'Pending' && request.jobName) {
      jobStatus = await jobs.status(request.jobName).catch(() => null);
    }
    res.json({
      id, type: request.type, status: request.status, result: (request.result ?? null) as RequestView['result'],
      jobName: request.jobName, jobStatus, createdUtc: request.createdUtc, completedUtc: request.completedUtc,
    } satisfies RequestView);
  });

  async function reviewable(id: unknown): Promise<UserRecord> {
    const record = await repo.getUser(guid(id));
    if (!record) throw new HttpError(404, 'notFound', 'User not found');
    if (!isReviewable(record)) throw new HttpError(409, 'notInReview', 'The user is not waiting for review');
    return record;
  }

  api.post('/review/:id/approve', requireRole('Admin'), async (req, res) => {
    await requireSetup();
    const confirmUpn = text(req.body?.confirmUpn, 'confirmUpn', 320, 1);
    const record = await reviewable(req.params.id);
    if (confirmUpn !== record.upn) throw new HttpError(400, 'upnMismatch', 'The user principal name does not match');
    // The engine refuses to delete anything that changed since the Admin looked at this evidence.
    const seen = req.body?.evidence;
    if (record.evidence && !seen) throw new HttpError(400, 'invalidInput', 'The reviewed evidence is missing; reload the page');
    const reviewed = seen
      ? {
        mailboxGuid: guid(seen.currentGuid, 'evidence.currentGuid'),
        userItems: wholeNumber(seen.userItems ?? 0, 'evidence.userItems'),
        capturedUtc: text(seen.capturedUtc, 'evidence.capturedUtc', 64),
      }
      : {};
    await submit(res, 'Approve', { id: record.id, confirmUpn, ...reviewed });
  });

  api.post('/review/:id/reject', requireRole('Admin'), async (req, res) => {
    const note = text(req.body?.note, 'note', 1000);
    const record = await reviewable(req.params.id);
    await submit(res, 'Reject', { id: record.id, note });
  });

  api.post('/review/:id/reopen', requireRole('Admin'), async (req, res) => {
    const record = await repo.getUser(guid(req.params.id));
    if (!record) throw new HttpError(404, 'notFound', 'User not found');
    if (record.state !== 'Kept') throw new HttpError(409, 'notKept', 'The mailbox is not marked as kept');
    await submit(res, 'Reopen', { id: record.id });
  });

  api.post('/run', requireRole('Operator'), async (req, res) => {
    const action = oneOf(req.body?.action, RUN_ACTIONS, 'action');
    if (action === 'AddBatch' || action === 'Remediate') await requireSetup();
    const jobName = randomUUID();
    if (!(await startJob(jobName, { Action: action }))) throw new HttpError(502, 'jobStartFailed', 'Could not start the job');
    res.status(202).json({ jobName });
  });

  api.get('/jobs/:name', async (req, res) => {
    const name = guid(req.params.name, 'name');
    const status = await jobs.status(name);
    if (status === null) throw new HttpError(404, 'notFound', 'Job not found');
    res.json({ name, status });
  });

  api.get('/activity', async (req, res) => {
    const search = query(req.query.search).trim().toLowerCase();
    const action = query(req.query.action);
    const actor = query(req.query.actor).trim().toLowerCase();
    const result = query(req.query.result);
    if (action && !/^\w{1,60}$/.test(action)) throw new HttpError(400, 'invalidInput', 'Invalid action');
    if (result && !/^\w{1,30}$/.test(result)) throw new HttpError(400, 'invalidInput', 'Invalid result');
    const day = /^\d{4}-\d{2}-\d{2}$/;
    const from = query(req.query.from);
    const to = query(req.query.to);
    const invalidDay = (v: string) => v && (!day.test(v) || Number.isNaN(Date.parse(v)));
    if (invalidDay(from) || invalidDay(to)) throw new HttpError(400, 'invalidInput', 'Dates must be YYYY-MM-DD');
    const pageSize = intInRange(req.query.pageSize, 25, 1, 200);
    const page = intInRange(req.query.page, 1, 1, 100000);

    // The storage applies the exact filters; only text search needs the rows here.
    const all = await repo.listAudit({ from, to, equals: { ...(action && { action }), ...(result && { result }) } });
    const items = all.filter((e) =>
      (!actor || e.actor.toLowerCase().includes(actor))
      && (!search || [e.targetUpn, e.action, e.details, e.actor].some((v) => v.toLowerCase().includes(search))));
    res.json({
      items: items.slice((page - 1) * pageSize, page * pageSize),
      total: items.length, page, pageSize,
      truncated: all.length >= AUDIT_CAP,
    } satisfies ActivityPage);
  });

  api.get('/reports', async (_req, res) => {
    const [metrics, users, remediations] = await Promise.all([repo.listMetrics(), repo.listUsers(),
      repo.listAudit({ limit: REPORT_ROWS, anyOf: { column: 'action', values: REMEDIATION_ACTIONS } })]);
    const reasonCounts = new Map<string, number>();
    for (const u of users) {
      if (u.state !== 'Blocked') continue;
      for (const code of new Set(u.reasons.map((r) => r.code))) reasonCounts.set(code, (reasonCounts.get(code) ?? 0) + 1);
    }
    res.json({
      metrics,
      blockReasons: [...reasonCounts].map(([code, count]) => ({ code, count })).sort((a, b) => b.count - a.count),
      remediations,
    } satisfies Reports);
  });

  api.get('/settings', async (_req, res) => {
    res.json(await repo.getSettings());
  });

  /** The body merged over the current settings, or a 400 naming the invalid keys. */
  function parseSettings(body: unknown, current: Settings): Settings {
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError(400, 'invalidInput', 'Expected an object');
    const extra = Object.keys(body).filter((k) => !EDITABLE_KEYS.includes(k as EditableKey));
    if (extra.length) throw new HttpError(400, 'invalidSettings', 'Unknown or read-only settings', extra);
    const changesIn = body as Record<string, unknown>;
    const schedule = changesIn.addSchedule;
    if (schedule !== undefined && (!schedule || typeof schedule !== 'object' || Array.isArray(schedule))) {
      throw new HttpError(400, 'invalidSettings', 'Invalid settings', ['addSchedule']);
    }
    const scheduleIn = schedule as Partial<typeof current.addSchedule> | undefined;
    const days = Array.isArray(scheduleIn?.days) ? [...scheduleIn.days].sort() : current.addSchedule.days;
    const merged = {
      ...current,
      ...changesIn,
      addSchedule: {
        enabled: scheduleIn?.enabled ?? current.addSchedule.enabled,
        days: scheduleIn?.days !== undefined && !Array.isArray(scheduleIn.days) ? scheduleIn.days : days,
        time: scheduleIn?.time ?? current.addSchedule.time,
        timeZone: scheduleIn?.timeZone ?? current.addSchedule.timeZone,
      },
    };
    const invalid = validateSettings(merged);
    if (invalid.length) throw new HttpError(400, 'invalidSettings', 'Invalid settings', invalid);
    return merged;
  }

  api.put('/settings', requireRole('Admin'), async (req, res) => {
    const current = await repo.getSettings();
    const merged = parseSettings(req.body, current);
    const changed: Record<string, unknown> = {};
    const previous: Record<string, unknown> = {};
    for (const key of EDITABLE_KEYS) {
      previous[key] = current[key];
      if (JSON.stringify(merged[key]) !== JSON.stringify(current[key])) changed[key] = merged[key];
    }
    if (!Object.keys(changed).length) {
      res.json({ unchanged: true });
      return;
    }
    await submit(res, 'Settings', { ...changed, previous });
  });

  api.post('/setup/complete', requireRole('Admin'), async (req, res) => {
    const current = await repo.getSettings();
    if (current.setupCompletedUtc) throw new HttpError(409, 'setupCompleted', 'First Setup is already completed');
    const merged = parseSettings(req.body, current);
    await submit(res, 'CompleteSetup', Object.fromEntries(EDITABLE_KEYS.map((k) => [k, merged[k]])));
  });

  api.post('/settings/resume', requireRole('Admin'), async (_req, res) => {
    await submit(res, 'Resume', {});
  });

  api.use((_req, _res, next) => next(new HttpError(404, 'notFound', 'Not found')));

  return api;
}
