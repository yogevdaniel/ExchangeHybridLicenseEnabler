import type { AddressInfo } from 'node:net';
import type { Server } from 'node:http';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { createApp } from '../server/src/app.ts';
import type { Principal } from '../server/src/auth.ts';
import { MemoryTableStore } from '../server/src/fake/store.ts';
import { fromRow, toRow } from '../server/src/rows.ts';
import type { Jobs } from '../server/src/services.ts';
import { DEFAULT_SETTINGS, EDITABLE_KEYS } from '../shared/settings.ts';

const ADMIN_ID = '11111111-1111-4111-8111-111111111111';
const USER_ID = '22222222-2222-4222-8222-222222222222';
const principal = (role: string): Principal => ({ oid: ADMIN_ID, upn: `${role.toLowerCase()}@contoso.com`, name: role, roles: role === 'None' ? [] : [role] });

let store: MemoryTableStore;
let started: { jobName: string; parameters: Record<string, string> }[];
let failJobs: boolean;
const servers: Server[] = [];

const jobs: Jobs = {
  async start(jobName, parameters) {
    if (failJobs) throw new Error('ARM unavailable');
    started.push({ jobName, parameters });
  },
  status: async () => 'Running',
};

const app = () => createApp({
  verifyToken: async (token) => {
    if (!['Reader', 'Operator', 'Admin', 'None'].includes(token)) throw new Error('bad token');
    return principal(token);
  },
  store,
  jobs,
  directory: { searchUsers: async () => [], findByUpns: async () => [], searchGroups: async () => [], groupMembers: async () => ({ items: [], truncated: false }) },
  authConfig: { tenantId: 't', clientId: 'c', scope: 'api://c/access_as_user' },
  version: 'test',
  alertsConfigured: false,
});

async function serve(target = app()) {
  const server = target.listen(0, '127.0.0.1');
  servers.push(server);
  await new Promise((r) => server.once('listening', r));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

let base: string;
const call = async (method: string, path: string, role?: string, body?: unknown) => {
  const res = await fetch(base + path, {
    method,
    headers: { ...(role && { Authorization: `Bearer ${role}` }), ...(body !== undefined && { 'Content-Type': 'application/json' }) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: res.status, headers: res.headers, body: (await res.json()) as any };
};

const requests = async () => (await store.list('requests', { partitionKey: 'req' })).map((row) => ({ row, data: fromRow<Record<string, any>>(row)! }));

beforeEach(async () => {
  store = new MemoryTableStore();
  started = [];
  failJobs = false;
  store.upsert('config', toRow('config', 'settings', { ...DEFAULT_SETTINGS, setupCompletedUtc: '2026-01-01T00:00:00Z' }));
  store.upsert('users', toRow('user', USER_ID, {
    id: USER_ID, upn: 'user1@contoso.com', displayName: 'User One', state: 'NeedsReview', source: 'App', reasons: [],
  }, { state: 'NeedsReview', upn: 'user1@contoso.com' }));
  base = await serve();
});

afterAll(() => servers.forEach((s) => s.close()));

describe('authentication and roles', () => {
  it('requires a valid token and an app role', async () => {
    expect((await call('GET', '/api/me')).status).toBe(401);
    expect((await call('GET', '/api/me', 'forged')).status).toBe(401);
    const noRole = await call('GET', '/api/me', 'None');
    expect(noRole.status).toBe(403);
    expect(noRole.body.error.code).toBe('noAccess');
    expect((await call('GET', '/api/me', 'Reader')).body.role).toBe('Reader');
  });

  it('forbids Readers and Operators from Admin actions without writing anything', async () => {
    for (const role of ['Reader', 'Operator']) {
      expect((await call('POST', `/api/review/${USER_ID}/approve`, role, { confirmUpn: 'user1@contoso.com' })).status).toBe(403);
      expect((await call('POST', `/api/review/${USER_ID}/reject`, role, { note: '' })).status).toBe(403);
      expect((await call('PUT', '/api/settings', role, { batchSize: 5 })).status).toBe(403);
      expect((await call('POST', '/api/settings/resume', role)).status).toBe(403);
    }
    expect((await call('POST', '/api/run', 'Reader', { action: 'Monitor' })).status).toBe(403);
    expect((await call('POST', '/api/rollout/queue', 'Reader', { ids: [USER_ID] })).status).toBe(403);
    expect(await requests()).toHaveLength(0);
    expect(started).toHaveLength(0);
  });
});

describe('dashboard warnings', () => {
  it('flags an engine that stopped running and missing alerts', async () => {
    store.upsert('config', toRow('config', 'status', { lastRunUtc: new Date(Date.now() - 2 * 3_600_000).toISOString() }));
    const view = await call('GET', '/api/dashboard', 'Reader');
    expect(view.body).toMatchObject({ stale: true, alertsConfigured: false });
    store.upsert('config', toRow('config', 'status', { lastRunUtc: new Date().toISOString() }));
    expect((await call('GET', '/api/dashboard', 'Reader')).body.stale).toBe(false);
  });
});

describe('first setup', () => {
  beforeEach(() => store.upsert('config', toRow('config', 'settings', DEFAULT_SETTINGS)));

  it('refuses queue, approve and changing runs until it is completed', async () => {
    expect((await call('GET', '/api/me', 'Reader')).body.setupCompleted).toBe(false);
    for (const [path, body] of [['/api/rollout/queue', { ids: [USER_ID] }], [`/api/review/${USER_ID}/approve`, { confirmUpn: 'user1@contoso.com' }], ['/api/run', { action: 'AddBatch' }], ['/api/run', { action: 'Remediate' }]] as const) {
      const res = await call('POST', path, 'Admin', body);
      expect(res.status, path).toBe(409);
      expect(res.body.error.code).toBe('setupRequired');
    }
    expect((await call('POST', '/api/run', 'Operator', { action: 'Monitor' })).status).toBe(202);
    expect(await requests()).toHaveLength(0);
  });

  it('lets only an Admin complete it, once, with validated settings', async () => {
    const full = { ...Object.fromEntries(EDITABLE_KEYS.map((k) => [k, DEFAULT_SETTINGS[k]])), batchSize: 3 };
    expect((await call('POST', '/api/setup/complete', 'Operator', full)).status).toBe(403);
    expect((await call('POST', '/api/setup/complete', 'Admin', { ...full, batchSize: 0 })).status).toBe(400);
    expect((await call('POST', '/api/setup/complete', 'Admin', full)).status).toBe(202);
    expect((await requests())[0].data).toMatchObject({ type: 'CompleteSetup', payload: { batchSize: 3, mode: 'ApprovalRequired' } });
    store.upsert('config', toRow('config', 'settings', { ...DEFAULT_SETTINGS, setupCompletedUtc: '2026-01-01T00:00:00Z' }));
    expect((await call('POST', '/api/setup/complete', 'Admin', full)).body.error.code).toBe('setupCompleted');
  });
});

describe('engine requests', () => {
  it('writes a pending request row and starts the runbook', async () => {
    const res = await call('POST', '/api/rollout/queue', 'Operator', { ids: [USER_ID] });
    expect(res.status).toBe(202);
    const [{ row, data }] = await requests();
    expect(row.rowKey).toBe(res.body.requestId);
    expect(row.rowKey).toMatch(/^\d{17}-[0-9a-f]{8}$/);
    expect(row.status).toBe('Pending');
    expect(data).toMatchObject({
      type: 'Queue', payload: { ids: [USER_ID] }, requestedBy: 'operator@contoso.com', requestedById: ADMIN_ID,
      requestedByRole: 'Operator', status: 'Pending', jobName: res.body.jobName,
    });
    expect(started).toEqual([{ jobName: res.body.jobName, parameters: { Action: 'ProcessRequests' } }]);

    const view = await call('GET', `/api/requests/${res.body.requestId}`, 'Operator');
    expect(view.body).toMatchObject({ status: 'Pending', jobStatus: 'Running', type: 'Queue' });
  });

  it('returns a preflight result that the engine stored in separate rows', async () => {
    const id = '20261225120000000-abcdef12';
    store.upsert('requests', toRow('req', id, { type: 'Preflight', status: 'Done', result: { itemChunks: 2 } }, { status: 'Done' }));
    store.upsert('requests', toRow('res', `${id}-0`, { items: [{ id: 'a' }, { id: 'b' }] }));
    // PowerShell can write a single element instead of an array.
    store.upsert('requests', toRow('res', `${id}-1`, { items: { id: 'c' } }));
    const view = await call('GET', `/api/requests/${id}`, 'Operator');
    expect(view.body.result.items.map((i: { id: string }) => i.id)).toEqual(['a', 'b', 'c']);
  });

  it('keeps the request when the job cannot start', async () => {
    failJobs = true;
    const res = await call('POST', '/api/users/actions', 'Operator', { action: 'recheck', ids: [USER_ID] });
    expect(res.status).toBe(202);
    expect(res.body.jobStarted).toBe(false);
    expect((await requests())[0].data.type).toBe('Recheck');
    expect((await call('POST', '/api/run', 'Operator', { action: 'Monitor' })).status).toBe(502);
  });

  it('rejects invalid ids', async () => {
    expect((await call('POST', '/api/rollout/preflight', 'Operator', { ids: ["x' or 1"] })).status).toBe(400);
    const many = Array.from({ length: 501 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
    expect((await call('POST', '/api/rollout/preflight', 'Operator', { ids: many })).body.error.code).toBe('tooMany');
  });

  it('approves only when the typed UPN matches exactly', async () => {
    for (const confirmUpn of ['user2@contoso.com', 'USER1@contoso.com', 'user1@contoso.com ']) {
      const res = await call('POST', `/api/review/${USER_ID}/approve`, 'Admin', { confirmUpn });
      expect(res.body.error.code).toBe('upnMismatch');
    }
    expect(await requests()).toHaveLength(0);

    const res = await call('POST', `/api/review/${USER_ID}/approve`, 'Admin', { confirmUpn: 'user1@contoso.com' });
    expect(res.status).toBe(202);
    expect((await requests())[0].data).toMatchObject({ type: 'Approve', requestedByRole: 'Admin', payload: { id: USER_ID, confirmUpn: 'user1@contoso.com' } });
  });
  it('passes the evidence the Admin reviewed to the engine and requires it when there is evidence', async () => {
    const record = { id: USER_ID, upn: 'user1@contoso.com', displayName: 'User One', state: 'NeedsReview', source: 'App', reasons: [],
      evidence: { capturedUtc: '2026-12-25T10:00:00Z', currentGuid: ADMIN_ID, userItems: 3 } };
    store.upsert('users', toRow('user', USER_ID, record, { state: 'NeedsReview', upn: record.upn }));
    const missing = await call('POST', `/api/review/${USER_ID}/approve`, 'Admin', { confirmUpn: record.upn });
    expect(missing.body.error.code).toBe('invalidInput');
    expect(await requests()).toHaveLength(0);
    const res = await call('POST', `/api/review/${USER_ID}/approve`, 'Admin', { confirmUpn: record.upn, evidence: record.evidence });
    expect(res.status).toBe(202);
    expect((await requests())[0].data.payload).toEqual({
      id: USER_ID, confirmUpn: record.upn, mailboxGuid: ADMIN_ID, userItems: 3, capturedUtc: '2026-12-25T10:00:00Z',
    });
  });
});

describe('settings', () => {
  it.each([
    [{ batchSize: 0 }, 'batchSize'],
    [{ maxPerDay: 10001 }, 'maxPerDay'],
    [{ observationHours: 1.5 }, 'observationHours'],
    [{ circuitBreakerThreshold: '3' }, 'circuitBreakerThreshold'],
    [{ addSchedule: { time: '24:00' } }, 'addSchedule.time'],
    [{ addSchedule: { days: [7] } }, 'addSchedule.days'],
    [{ addSchedule: { timeZone: 'Mars/Olympus' } }, 'addSchedule.timeZone'],
    [{ mode: 'Delete' }, 'mode'],
    [{ groupId: ADMIN_ID }, 'groupId'],
  ])('rejects %j', async (body, field) => {
    const res = await call('PUT', '/api/settings', 'Admin', body);
    expect(res.status).toBe(400);
    expect(res.body.error.fields).toContain(field);
    expect(await requests()).toHaveLength(0);
  });

  it('sends only changed keys plus the previous values', async () => {
    const res = await call('PUT', '/api/settings', 'Admin', { batchSize: 20, maxPerDay: 50, addSchedule: { time: '10:30' } });
    expect(res.status).toBe(202);
    const { payload } = (await requests())[0].data;
    expect(Object.keys(payload).sort()).toEqual(['addSchedule', 'batchSize', 'previous']);
    expect(payload.addSchedule).toEqual({ ...DEFAULT_SETTINGS.addSchedule, time: '10:30' });
    expect(payload.previous.batchSize).toBe(10);
  });

  it('does nothing when nothing changed', async () => {
    const res = await call('PUT', '/api/settings', 'Admin', { batchSize: 10 });
    expect(res.body).toEqual({ unchanged: true });
    expect(await requests()).toHaveLength(0);
  });
});

describe('review of duplicates and kept mailboxes', () => {
  const save = (state: string, extra = {}) => store.upsert('users', toRow('user', USER_ID, {
    id: USER_ID, upn: 'user1@contoso.com', displayName: 'User One', state, source: 'App', reasons: [], ...extra,
  }));

  it('offers a reported duplicate for review until it is approved', async () => {
    save('Duplicate');
    expect((await call('GET', '/api/review', 'Reader')).body.items).toHaveLength(1);
    expect((await call('POST', `/api/review/${USER_ID}/reject`, 'Admin', { note: '' })).status).toBe(202);
    save('Duplicate', { approvedBy: 'admin@contoso.com' });
    expect((await call('GET', '/api/review', 'Reader')).body.items).toHaveLength(0);
    expect((await call('POST', `/api/review/${USER_ID}/reject`, 'Admin', { note: '' })).status).toBe(409);
  });

  it('lets only an Admin return a kept mailbox to review', async () => {
    save('Kept');
    expect((await call('POST', `/api/review/${USER_ID}/reopen`, 'Operator', {})).status).toBe(403);
    expect((await call('POST', `/api/review/${USER_ID}/reopen`, 'Admin', {})).status).toBe(202);
    expect((await requests())[0].data).toMatchObject({ type: 'Reopen', payload: { id: USER_ID } });
    save('Protected');
    expect((await call('POST', `/api/review/${USER_ID}/reopen`, 'Admin', {})).status).toBe(409);
  });
});

describe('activity', () => {
  const day = (offset: number) => new Date(Date.now() - offset * 86_400_000);
  const audit = (at: Date, action: string) => store.upsert('audit', {
    partitionKey: at.toISOString().slice(0, 7), rowKey: `${String(9999999999999 - at.getTime()).padStart(13, '0')}-${action}`,
    timeUtc: at.toISOString(), actor: 'engine', actorType: 'engine', action, targetId: '', targetUpn: '', result: 'Success', details: '', before: '', after: '', runId: '',
  });

  it('reads only the requested days and actions', async () => {
    const midnight = new Date(`${day(3).toISOString().slice(0, 10)}T00:00:00.000Z`);
    audit(day(1), 'Queued');
    audit(midnight, 'Remediated');
    audit(new Date(midnight.getTime() - 1), 'Queued');
    audit(day(40), 'MailboxKept');
    const only = midnight.toISOString().slice(0, 10);
    const names = async (q: string) => (await call('GET', `/api/activity?${q}`, 'Reader')).body.items.map((e: { action: string }) => e.action);
    expect(await names('')).toEqual(['Queued', 'Remediated', 'Queued', 'MailboxKept']);
    expect(await names(`from=${only}`)).toEqual(['Queued', 'Remediated']);
    expect(await names(`from=${only}&to=${only}`)).toEqual(['Remediated']);
    expect(await names('action=MailboxKept')).toEqual(['MailboxKept']);
    expect((await call('GET', '/api/activity?from=2026-13-45', 'Reader')).status).toBe(400);
    expect((await call('GET', '/api/reports', 'Reader')).body.remediations.map((e: { action: string }) => e.action)).toEqual(['Remediated', 'MailboxKept']);
  });
});

describe('public endpoints', () => {
  it('reports degraded health when storage fails', async () => {
    expect((await call('GET', '/api/health')).body).toEqual({ status: 'ok', storage: true, version: 'test' });
    store.get = async () => { throw new Error('forbidden'); };
    expect((await call('GET', '/api/health')).body).toMatchObject({ status: 'degraded', storage: false });
  });

  it('sets security headers and hides internal errors', async () => {
    store.list = async () => { throw new Error('secret connection detail'); };
    const res = await call('GET', '/api/users', 'Reader');
    expect(res.status).toBe(500);
    expect(JSON.stringify(res.body)).not.toContain('secret');
    expect(res.headers.get('content-security-policy')).toContain("frame-ancestors 'none'");
    expect(res.headers.get('x-content-type-options')).toBe('nosniff');
    expect(res.headers.get('referrer-policy')).toBe('no-referrer');
  });
});
