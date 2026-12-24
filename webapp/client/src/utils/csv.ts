/** Minimal RFC 4180 parser; detects comma, semicolon or tab from the first line. */
export function parseCsv(text: string): string[][] {
  const input = text.replace(/^\uFEFF/, '');
  const firstLine = input.split(/\r?\n/, 1)[0];
  const delimiter = firstLine.includes(',') ? ',' : firstLine.includes(';') ? ';' : firstLine.includes('\t') ? '\t' : ',';
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < input.length; i++) {
    const c = input[i];
    if (quoted) {
      if (c === '"' && input[i + 1] === '"') { cell += '"'; i++; }
      else if (c === '"') quoted = false;
      else cell += c;
    } else if (c === '"' && cell === '') quoted = true;
    else if (c === delimiter) { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && input[i + 1] === '\n') i++;
      row.push(cell); rows.push(row); row = []; cell = '';
    } else cell += c;
  }
  if (cell !== '' || row.length) { row.push(cell); rows.push(row); }
  return rows.filter((r) => r.some((v) => v.trim()));
}

/** Reads the "upn" column when there is a header, otherwise the first column. */
export function extractUpns(text: string): { upns: string[]; invalid: string[] } {
  const rows = parseCsv(text);
  const header = rows[0]?.map((v) => v.trim().toLowerCase()) ?? [];
  const column = header.indexOf('upn');
  const values = (column >= 0 ? rows.slice(1) : rows).map((r) => (r[Math.max(column, 0)] ?? '').trim()).filter(Boolean);
  const upns = new Map<string, string>();
  const invalid: string[] = [];
  for (const v of values) {
    if (/^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+$/.test(v) && v.length <= 320) upns.set(v.toLowerCase(), v);
    else invalid.push(v);
  }
  return { upns: [...upns.values()], invalid };
}

type Cell = string | number | boolean | null | undefined;

// Spreadsheet apps run cells that start with these as formulas.
const FORMULA = /^[=+\-@\t\r\n]/;

function cellText(value: Cell): string {
  if (value === null || value === undefined) return '';
  const text = String(value);
  const safe = typeof value === 'string' && FORMULA.test(text) ? `'${text}` : text;
  return `"${safe.replaceAll('"', '""')}"`;
}

/** UTF-8 BOM so Excel reads Hebrew correctly. */
export function toCsv(headers: string[], rows: Cell[][]): string {
  return '\uFEFF' + [headers, ...rows].map((r) => r.map(cellText).join(',')).join('\r\n') + '\r\n';
}
