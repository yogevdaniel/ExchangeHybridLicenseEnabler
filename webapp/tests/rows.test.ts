import { describe, expect, it } from 'vitest';
import { CHUNK_SIZE, fromRow, toRow } from '../server/src/rows.ts';

describe('chunked JSON rows', () => {
  it('round-trips large objects, keeping surrogate pairs together', () => {
    // Put an emoji exactly across the first chunk boundary of {"text":"..."}.
    const prefix = '{"text":"'.length;
    const data = { text: `${'a'.repeat(CHUNK_SIZE - prefix - 1)}😀${'ש'.repeat(CHUNK_SIZE * 2)}` };
    const row = toRow('req', 'r1', data, { status: 'Pending' });
    const chunks = Object.keys(row).filter((k) => /^data\d*$/.test(k)).map((k) => row[k] as string);
    expect(chunks.length).toBe(4);
    for (const chunk of chunks) {
      expect(chunk.length).toBeLessThanOrEqual(CHUNK_SIZE);
      // Survives UTF-8 encoding, so no chunk holds half a surrogate pair.
      expect(Buffer.from(chunk, 'utf8').toString('utf8')).toBe(chunk);
    }
    expect(fromRow(row)).toEqual(data);
  });
});
