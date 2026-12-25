import { describe, expect, it } from 'vitest';
import { tableFilter } from '../server/src/azure.ts';

describe('Azure Table filter', () => {
  it('quotes and escapes every value', () => {
    expect(tableFilter({ partitionKey: '2026-12', equals: { targetId: "a' or PartitionKey ne 'x" } }))
      .toBe("PartitionKey eq '2026-12' and targetId eq 'a'' or PartitionKey ne ''x'");
  });

  it('combines row bounds and alternatives', () => {
    expect(tableFilter({ partitionKey: 'p', rowKeys: { from: '1', before: '2' }, anyOf: { column: 'action', values: ['A', 'B'] } }))
      .toBe("PartitionKey eq 'p' and RowKey ge '1' and RowKey lt '2' and (action eq 'A' or action eq 'B')");
  });
});
