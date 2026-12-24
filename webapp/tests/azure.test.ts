import { describe, expect, it } from 'vitest';
import { tableFilter } from '../server/src/azure.ts';

describe('Azure Table filter', () => {
  it('quotes and escapes every value', () => {
    expect(tableFilter({ partitionKey: '2026-12', equals: { targetId: "a' or PartitionKey ne 'x" } }))
      .toBe("PartitionKey eq '2026-12' and targetId eq 'a'' or PartitionKey ne ''x'");
  });
});
