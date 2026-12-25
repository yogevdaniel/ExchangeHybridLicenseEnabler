import type { AuditEntry, Metric, Reason, Settings, Status, UserRecord } from '../../shared/types.ts';
import { DEFAULT_SETTINGS } from '../../shared/settings.ts';
import { fromRow, toRow, type Row } from './rows.ts';

export interface ListQuery {
  partitionKey: string;
  equals?: Record<string, string>;
  /** The column has one of these values. */
  anyOf?: { column: string; values: readonly string[] };
  /** RowKey bounds: from is inclusive, before is exclusive. */
  rowKeys?: { from?: string; before?: string };
  limit?: number;
}

/** Rows within a partition are returned in ascending RowKey order, as Azure Tables does. */
export interface TableStore {
  get(table: string, partitionKey: string, rowKey: string): Promise<Row | null>;
  list(table: string, query: ListQuery): Promise<Row[]>;
  insert(table: string, row: Row): Promise<void>;
}

export interface StoredRequest {
  type: string;
  payload: Record<string, unknown>;
  requestedBy: string;
  requestedById: string;
  requestedByRole: 'Admin' | 'Operator';
  status: 'Pending' | 'Done' | 'Failed';
  createdUtc: string;
  jobName: string;
  completedUtc?: string;
  result?: unknown;
}

export const AUDIT_MONTHS = 12;
export const AUDIT_CAP = 20000;

/** Dates are UTC days (YYYY-MM-DD), both inclusive. */
export interface AuditQuery {
  limit?: number;
  equals?: Record<string, string>;
  anyOf?: ListQuery['anyOf'];
  from?: string;
  to?: string;
}

// The engine names audit rows by reverse time, so the newest comes first: 13 digits of 9999999999999 - ms.
const auditKey = (ms: number) => String(9999999999999 - ms).padStart(13, '0');
const DAY_MS = 86_400_000;

// PowerShell can write a single element instead of an array, or [null] for an empty one.
const list = <T>(value: unknown): T[] => (Array.isArray(value) ? value : value == null ? [] : [value]).filter((v) => v != null) as T[];
const str = (value: unknown): string => (value == null ? '' : String(value));

const reasons = (value: unknown): Reason[] =>
  list<Reason>(value).map((r) => ({ code: str(r.code), args: list<unknown>(r.args).map(str), message: str(r.message), fix: str(r.fix) }));

function normalizeUser(user: UserRecord): UserRecord {
  const e = user.evidence;
  return {
    ...user,
    displayName: str(user.displayName) || str(user.upn),
    source: user.source === 'Outside' ? 'Outside' : 'App',
    reasons: reasons(user.reasons),
    evidence: e
      ? {
        ...e, folders: list(e.folders), holds: list(e.holds), licenseSources: list(e.licenseSources), errors: list(e.errors),
        softDeleted: list<{ exchangeGuid: unknown; holds: unknown }>(e.softDeleted).map((m) => ({ exchangeGuid: str(m.exchangeGuid), holds: list<string>(m.holds) })),
      }
      : null,
  };
}

export function monthPartitions(now: Date, count = AUDIT_MONTHS): string[] {
  return Array.from({ length: count }, (_, i) =>
    new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - i, 1)).toISOString().slice(0, 7));
}

function toAudit(row: Row): AuditEntry {
  return {
    id: `${row.partitionKey}_${row.rowKey}`,
    timeUtc: str(row.timeUtc), actor: str(row.actor), actorType: str(row.actorType), action: str(row.action),
    targetId: str(row.targetId), targetUpn: str(row.targetUpn), result: str(row.result), details: str(row.details),
    before: str(row.before), after: str(row.after), runId: str(row.runId),
  };
}

export function createRepo(store: TableStore, now: () => Date = () => new Date()) {
  const readConfig = async <T>(key: 'settings' | 'status') => fromRow<T>(await store.get('config', 'config', key));

  return {
    async ping() {
      await store.get('config', 'config', 'settings');
    },

    async getSettings(): Promise<Settings> {
      const stored = (await readConfig<Partial<Settings>>('settings')) ?? {};
      const schedule = { ...DEFAULT_SETTINGS.addSchedule, ...(stored.addSchedule ?? {}) };
      return { ...DEFAULT_SETTINGS, ...stored, addSchedule: { ...schedule, days: list<number>(schedule.days).map(Number) }, setupPrefilled: list<string>(stored.setupPrefilled).map(str) };
    },

    async getStatus(): Promise<Status> {
      const s = (await readConfig<Partial<Status>>('status')) ?? {};
      return {
        ...s,
        paused: s.paused === true,
        pauseReason: str(s.pauseReason),
        alerts: list<Status['alerts'][number]>(s.alerts).map((a) => ({ ...a, args: list<unknown>(a.args).map(str) })),
        counters: { prevented: Number(s.counters?.prevented ?? 0), remediated: Number(s.counters?.remediated ?? 0) },
      };
    },

    async listUsers(): Promise<UserRecord[]> {
      const rows = await store.list('users', { partitionKey: 'user' });
      return rows.map((r) => fromRow<UserRecord>(r)).filter((u): u is UserRecord => !!u).map(normalizeUser);
    },

    async getUser(id: string): Promise<UserRecord | null> {
      const user = fromRow<UserRecord>(await store.get('users', 'user', id));
      return user ? normalizeUser(user) : null;
    },

    /** Newest first. Partitions are months and RowKeys are reverse time. */
    async listAudit({ limit = AUDIT_CAP, equals, anyOf, from, to }: AuditQuery = {}): Promise<AuditEntry[]> {
      const months = monthPartitions(now()).filter((m) => (!from || m >= from.slice(0, 7)) && (!to || m <= to.slice(0, 7)));
      const rowKeys = {
        ...(to && { from: auditKey(Date.parse(to) + DAY_MS - 1) }),
        ...(from && { before: auditKey(Date.parse(from) - 1) }),
      };
      const query = (partitionKey: string, max: number) => store.list('audit', { partitionKey, equals, anyOf, rowKeys, limit: max });
      const rows: Row[] = [];
      // One month at a time for a page or a full read, so no more than the limit is held; a short filtered list reads them together.
      if (limit < 100 || limit > 1000) {
        for (const month of months) {
          rows.push(...(await query(month, limit - rows.length)));
          if (rows.length >= limit) break;
        }
      } else {
        for (const part of await Promise.all(months.map((m) => query(m, limit)))) rows.push(...part);
      }
      return rows.slice(0, limit).map(toAudit);
    },

    async listMetrics(): Promise<Metric[]> {
      const rows = await store.list('metrics', { partitionKey: 'metrics' });
      return rows.map((r) => fromRow<Metric>(r)).filter((m): m is Metric => !!m).sort((a, b) => a.date.localeCompare(b.date));
    },

    async insertRequest(rowKey: string, request: StoredRequest) {
      await store.insert('requests', toRow('req', rowKey, request, { status: request.status }));
    },

    async getRequest(rowKey: string): Promise<StoredRequest | null> {
      const row = await store.get('requests', 'req', rowKey);
      const data = fromRow<StoredRequest>(row);
      if (!data) return null;
      const result = data.result as { itemChunks?: number } | undefined;
      if (result?.itemChunks) {
        const rows = await Promise.all(Array.from({ length: Number(result.itemChunks) }, (_, i) => store.get('requests', 'res', `${rowKey}-${i}`)));
        data.result = { ...result, items: rows.flatMap((r) => list(fromRow<{ items: unknown }>(r)?.items)) };
      }
      return { ...data, status: (str(row!.status) || data.status) as StoredRequest['status'] };
    },
  };
}

export type Repo = ReturnType<typeof createRepo>;
