// Small accessible charts. Bars are CSS (mirror automatically); the SVG line chart mirrors itself in RTL.
import { useState } from 'react';
import { useI18n } from '../prefs.tsx';
import { RouterLink } from '../router.tsx';

export interface BarItem {
  key: string;
  label: string;
  value: number;
  color: number;
  href?: string;
}

const color = (n: number) => `var(--chart-${n})`;

export function BarList({ items, label }: { items: BarItem[]; label: string }) {
  const { number } = useI18n();
  const max = Math.max(1, ...items.map((i) => i.value));
  return (
    <ul className="bar-list" aria-label={label}>
      {items.map((item) => (
        <li key={item.key}>
          <span className="bar-label">
            {item.href ? <RouterLink to={item.href}>{item.label}</RouterLink> : item.label}
          </span>
          <span className="bar-track" aria-hidden="true">
            <span className="bar-fill" style={{ inlineSize: `${(item.value / max) * 100}%`, background: color(item.color) }} />
          </span>
          <span className="bar-value">{number(item.value)}</span>
        </li>
      ))}
    </ul>
  );
}

export function SegmentBar({ segments, summary }:
  { segments: { key: string; label: string; value: number; color: number }[]; summary: string }) {
  const { number } = useI18n();
  const total = segments.reduce((sum, s) => sum + s.value, 0);
  return (
    <div>
      <div className="segment-bar" role="img" aria-label={summary}>
        {segments.filter((s) => s.value > 0).map((s) => (
          <span key={s.key} title={`${s.label}: ${number(s.value)}`}
            style={{ flexGrow: s.value / Math.max(1, total), background: color(s.color) }} />
        ))}
      </div>
      <ul className="legend">
        {segments.map((s) => (
          <li key={s.key}>
            <span className="swatch" style={{ background: color(s.color) }} aria-hidden="true" />
            {s.label} <strong>{number(s.value)}</strong>
          </li>
        ))}
      </ul>
    </div>
  );
}

export interface Series {
  key: string;
  label: string;
  color: number;
  values: number[];
}

const W = 720;
const H = 260;
const PAD = { start: 40, end: 16, top: 12, bottom: 28 };

function niceMax(value: number): number {
  const step = Math.pow(10, Math.floor(Math.log10(Math.max(value, 1))));
  return Math.max(4, Math.ceil(value / step / 4) * step * 4 || 4);
}

export function LineChart({ dates, series, summary }: { dates: string[]; series: Series[]; summary: string }) {
  const { rtl, shortDate, number } = useI18n();
  const [hidden, setHidden] = useState<Set<string>>(new Set());
  const visible = series.filter((s) => !hidden.has(s.key));
  const max = niceMax(Math.max(0, ...visible.flatMap((s) => s.values)));
  const plotW = W - PAD.start - PAD.end;
  const plotH = H - PAD.top - PAD.bottom;
  // The time axis runs right-to-left in RTL.
  const mirror = (x: number) => (rtl ? W - x : x);
  const x = (i: number) => mirror(PAD.start + (dates.length > 1 ? (i / (dates.length - 1)) * plotW : plotW / 2));
  const y = (v: number) => PAD.top + plotH - (v / max) * plotH;
  const ticks = [0, 1, 2, 3, 4].map((i) => (max / 4) * i);
  const labels = [...new Set([0, Math.floor((dates.length - 1) / 2), dates.length - 1])].filter((i) => i >= 0);

  return (
    <figure className="chart">
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={summary} direction="ltr">
        {ticks.map((tick) => (
          <g key={tick}>
            <line x1={mirror(PAD.start)} x2={mirror(W - PAD.end)} y1={y(tick)} y2={y(tick)} className="grid-line" />
            <text x={mirror(PAD.start - 8)} y={y(tick) + 4} textAnchor={rtl ? 'start' : 'end'} className="axis">{number(tick)}</text>
          </g>
        ))}
        {labels.map((i) => (
          <text key={i} x={x(i)} y={H - 8} className="axis" style={{ direction: rtl ? 'rtl' : 'ltr' }}
            textAnchor={i === 0 ? 'start' : i === dates.length - 1 ? 'end' : 'middle'}>
            {shortDate(dates[i])}
          </text>
        ))}
        {visible.map((s) => (
          <g key={s.key} style={{ color: color(s.color) }}>
            <polyline fill="none" stroke="currentColor" strokeWidth="2.5" strokeLinejoin="round"
              points={s.values.map((v, i) => `${x(i)},${y(v)}`).join(' ')} />
            {s.values.map((v, i) => (
              <circle key={i} cx={x(i)} cy={y(v)} r={i === s.values.length - 1 ? 3.5 : 5} fill="currentColor"
                opacity={i === s.values.length - 1 ? 1 : 0}>
                <title>{`${shortDate(dates[i])} · ${s.label}: ${number(v)}`}</title>
              </circle>
            ))}
          </g>
        ))}
      </svg>
      <figcaption className="legend">
        {series.map((s) => (
          <button key={s.key} type="button" className="legend-toggle" aria-pressed={!hidden.has(s.key)}
            onClick={() => setHidden((h) => {
              const next = new Set(h);
              if (next.has(s.key)) next.delete(s.key); else next.add(s.key);
              return next;
            })}>
            <span className="swatch" style={{ background: color(s.color) }} aria-hidden="true" />
            {s.label}
          </button>
        ))}
      </figcaption>
    </figure>
  );
}
