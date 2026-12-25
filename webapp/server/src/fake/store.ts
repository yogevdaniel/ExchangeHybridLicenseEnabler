// Development only. Never imported by index.ts, so it is not part of dist\server.js.
import type { ListQuery, TableStore } from '../repo.ts';
import type { Row } from '../rows.ts';

export class MemoryTableStore implements TableStore {
  private tables = new Map<string, Map<string, Row>>();

  private table(name: string): Map<string, Row> {
    let t = this.tables.get(name);
    if (!t) this.tables.set(name, (t = new Map()));
    return t;
  }

  async get(table: string, partitionKey: string, rowKey: string) {
    const row = this.table(table).get(`${partitionKey}|${rowKey}`);
    return row ? { ...row } : null;
  }

  async list(table: string, { partitionKey, equals, anyOf, rowKeys, limit }: ListQuery) {
    const rows = [...this.table(table).values()]
      .filter((r) => r.partitionKey === partitionKey && Object.entries(equals ?? {}).every(([k, v]) => r[k] === v))
      .filter((r) => (!anyOf || anyOf.values.includes(String(r[anyOf.column])))
        && (!rowKeys?.from || r.rowKey >= rowKeys.from) && (!rowKeys?.before || r.rowKey < rowKeys.before))
      .sort((a, b) => (a.rowKey < b.rowKey ? -1 : a.rowKey > b.rowKey ? 1 : 0))
      .map((r) => ({ ...r }));
    return limit ? rows.slice(0, limit) : rows;
  }

  async insert(table: string, row: Row) {
    const key = `${row.partitionKey}|${row.rowKey}`;
    if (this.table(table).has(key)) throw new Error('EntityAlreadyExists');
    this.table(table).set(key, { ...row });
  }

  upsert(table: string, row: Row) {
    this.table(table).set(`${row.partitionKey}|${row.rowKey}`, { ...row });
  }
}
