import { TableClient, RestError } from '@azure/data-tables';
import { ManagedIdentityCredential, type TokenCredential } from '@azure/identity';
import type { DirectoryGroup, DirectoryUser } from '../../shared/types.ts';
import type { ListQuery, TableStore } from './repo.ts';
import type { Row } from './rows.ts';
import type { Directory, Jobs } from './services.ts';

export function createCredential(): TokenCredential {
  return new ManagedIdentityCredential();
}

const quote = (value: string) => `'${value.replaceAll("'", "''")}'`;

function toRowShape(entity: Record<string, unknown>): Row {
  const { etag: _etag, timestamp: _ts, 'odata.metadata': _meta, ...row } = entity;
  return row as Row;
}

export function tableFilter({ partitionKey, equals, anyOf, rowKeys }: ListQuery): string {
  // Column names come from code, never from user input.
  const parts = [['PartitionKey', partitionKey], ...Object.entries(equals ?? {})].map(([column, value]) => `${column} eq ${quote(value)}`);
  if (rowKeys?.from) parts.push(`RowKey ge ${quote(rowKeys.from)}`);
  if (rowKeys?.before) parts.push(`RowKey lt ${quote(rowKeys.before)}`);
  if (anyOf) parts.push(`(${anyOf.values.map((v) => `${anyOf.column} eq ${quote(v)}`).join(' or ')})`);
  return parts.join(' and ');
}

export function createTableStore(account: string, credential: TokenCredential): TableStore {
  const clients = new Map<string, TableClient>();
  const client = (table: string) => {
    let c = clients.get(table);
    if (!c) clients.set(table, (c = new TableClient(`https://${account}.table.core.windows.net`, table, credential)));
    return c;
  };
  return {
    async get(table, partitionKey, rowKey) {
      try {
        return toRowShape(await client(table).getEntity(partitionKey, rowKey));
      } catch (error) {
        if (error instanceof RestError && error.statusCode === 404) return null;
        throw error;
      }
    },
    async list(table, query) {
      const rows: Row[] = [];
      for await (const entity of client(table).listEntities({ queryOptions: { filter: tableFilter(query) } })) {
        rows.push(toRowShape(entity));
        if (query.limit && rows.length >= query.limit) break;
      }
      return rows;
    },
    async insert(table, row) {
      await client(table).createEntity(row);
    },
  };
}

async function authorized(credential: TokenCredential, scope: string, url: string, init: RequestInit = {}): Promise<Response> {
  const token = await credential.getToken(scope);
  if (!token) throw new Error(`No token for ${scope}`);
  for (let attempt = 1; ; attempt++) {
    const res = await fetch(url, {
      ...init,
      signal: AbortSignal.timeout(20_000),
      headers: { ...init.headers, Authorization: `Bearer ${token.token}` },
    });
    const retryable = res.status === 429 || res.status === 503;
    if (!retryable || attempt >= 3) return res;
    const wait = Math.min(Number(res.headers.get('retry-after')) || attempt * 2, 10);
    await new Promise((r) => setTimeout(r, wait * 1000));
  }
}

export function createJobs(automationAccountId: string, runbookName: string, credential: TokenCredential): Jobs {
  const arm = 'https://management.azure.com';
  const url = (name: string) => `${arm}${automationAccountId}/jobs/${encodeURIComponent(name)}?api-version=2023-11-01`;
  const scope = `${arm}/.default`;
  return {
    async start(jobName, parameters) {
      const res = await authorized(credential, scope, url(jobName), {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ properties: { runbook: { name: runbookName }, parameters } }),
      });
      if (!res.ok) throw new Error(`Starting the runbook failed: HTTP ${res.status} ${(await res.text()).slice(0, 500)}`);
    },
    async status(jobName) {
      const res = await authorized(credential, scope, url(jobName));
      if (res.status === 404) return null;
      if (!res.ok) throw new Error(`Reading the job failed: HTTP ${res.status}`);
      const job = (await res.json()) as { properties?: { status?: string } };
      return job.properties?.status ?? 'Unknown';
    },
  };
}

interface GraphUser {
  id: string;
  userPrincipalName?: string;
  displayName?: string;
  onPremisesSyncEnabled?: boolean | null;
  usageLocation?: string | null;
}

const USER_SELECT = 'id,userPrincipalName,displayName,onPremisesSyncEnabled,usageLocation';
const toUser = (u: GraphUser): DirectoryUser => ({
  id: u.id,
  upn: u.userPrincipalName ?? '',
  displayName: u.displayName ?? u.userPrincipalName ?? u.id,
  synced: u.onPremisesSyncEnabled === true,
  usageLocation: u.usageLocation ?? null,
});

export function createDirectory(credential: TokenCredential): Directory {
  const scope = 'https://graph.microsoft.com/.default';

  async function get<T>(pathOrUrl: string): Promise<{ value: T[]; '@odata.nextLink'?: string }> {
    const url = pathOrUrl.startsWith('https://graph.microsoft.com/') ? pathOrUrl : `https://graph.microsoft.com/v1.0/${pathOrUrl}`;
    const res = await authorized(credential, scope, url);
    if (res.status === 404) return { value: [] };
    if (!res.ok) throw new Error(`Graph request failed: HTTP ${res.status}`);
    return (await res.json()) as { value: T[]; '@odata.nextLink'?: string };
  }

  const startsWith = (fields: string[], q: string) => fields.map((f) => `startswith(${f},${quote(q)})`).join(' or ');
  // encodeURIComponent, not URLSearchParams: OData expects %20 for spaces.
  const odataQuery = (params: Record<string, string>) =>
    Object.entries(params).map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join('&');

  return {
    async searchUsers(q) {
      const params = odataQuery({ $filter: startsWith(['displayName', 'userPrincipalName'], q), $select: USER_SELECT, $top: '25' });
      return (await get<GraphUser>(`users?${params}`)).value.map(toUser);
    },
    async findByUpns(list) {
      const found: DirectoryUser[] = [];
      // Graph allows at most 15 values in an "in" filter.
      for (let i = 0; i < list.length; i += 15) {
        const values = list.slice(i, i + 15).map(quote).join(',');
        const params = odataQuery({ $filter: `userPrincipalName in (${values})`, $select: USER_SELECT, $top: '15' });
        found.push(...(await get<GraphUser>(`users?${params}`)).value.map(toUser));
      }
      return found;
    },
    async searchGroups(q) {
      const params = odataQuery({ $filter: startsWith(['displayName'], q), $select: 'id,displayName,description', $top: '25' });
      const res = await get<{ id: string; displayName?: string; description?: string | null }>(`groups?${params}`);
      return res.value.map((g): DirectoryGroup => ({ id: g.id, displayName: g.displayName ?? g.id, description: g.description ?? '' }));
    },
    async groupMembers(groupId, cap) {
      const items: DirectoryUser[] = [];
      let next: string | undefined = `groups/${encodeURIComponent(groupId)}/members/microsoft.graph.user?$select=${USER_SELECT}&$top=999`;
      while (next && items.length < cap) {
        const res: { value: GraphUser[]; '@odata.nextLink'?: string } = await get<GraphUser>(next);
        items.push(...res.value.map(toUser));
        next = res['@odata.nextLink'];
      }
      return { items: items.slice(0, cap), truncated: items.length > cap || !!next };
    },
  };
}
