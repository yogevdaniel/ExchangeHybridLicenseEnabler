// Table rows as the engine writes them: objects are JSON split into data, data1, data2...
export interface Row {
  partitionKey: string;
  rowKey: string;
  [column: string]: unknown;
}

export const CHUNK_SIZE = 30000;

export function toRow(partitionKey: string, rowKey: string, data: unknown, columns: Record<string, string> = {}): Row {
  const row: Row = { partitionKey, rowKey, ...columns };
  const json = JSON.stringify(data);
  let offset = 0;
  for (let i = 0; offset < json.length; i++) {
    let end = Math.min(offset + CHUNK_SIZE, json.length);
    // Never split a surrogate pair: a lone half would be corrupted when stored as UTF-8.
    const last = json.charCodeAt(end - 1);
    if (end < json.length && last >= 0xd800 && last <= 0xdbff) end -= 1;
    row[i ? `data${i}` : 'data'] = json.slice(offset, end);
    offset = end;
  }
  return row;
}

export function fromRow<T = Record<string, unknown>>(row: Row | null | undefined): T | null {
  if (!row) return null;
  let json = typeof row.data === 'string' ? row.data : '';
  for (let i = 1; typeof row[`data${i}`] === 'string'; i++) json += row[`data${i}`];
  if (!json) return null;
  try {
    return JSON.parse(json) as T;
  } catch {
    console.error(`Invalid JSON in row ${row.partitionKey}/${row.rowKey}`);
    return null;
  }
}
