import { Button, Table, TableBody, TableCell, TableHeader, TableHeaderCell, TableRow } from '@fluentui/react-components';
import { ArrowDownload20Regular, Print20Regular } from '@fluentui/react-icons';
import type { Metric, Reports } from '../../../shared/types.ts';
import { useQuery } from '../api.ts';
import { BarList, LineChart } from '../components/charts.tsx';
import { ErrorState, LoadingBlock, Ltr, PageHeader, ResultBadge, Section, TableScroll } from '../components/common.tsx';
import { useI18n } from '../prefs.tsx';
import { toCsv } from '../utils/csv.ts';

function downloadCsv(fileName: string, content: string) {
  const url = URL.createObjectURL(new Blob([content], { type: 'text/csv;charset=utf-8' }));
  const link = document.createElement('a');
  link.href = url;
  link.download = fileName;
  link.click();
  URL.revokeObjectURL(url);
}

const SERIES = [
  { key: 'added', color: 1 }, { key: 'protected', color: 2 }, { key: 'needsReview', color: 3 },
  { key: 'remediated', color: 5 }, { key: 'prevented', color: 6 },
] as const;

export default function ReportsPage() {
  const { data, error, loading, reload } = useQuery<Reports>('/reports');
  const { t, dateTime, date, number, lang } = useI18n();
  const today = new Date().toISOString().slice(0, 10);
  const exportButton = (label: string, run: () => void) => (
    <Button size="small" icon={<ArrowDownload20Regular />} onClick={run}>{label}</Button>
  );

  const header = (
    <PageHeader title={t('reports.title')} subtitle={t('reports.subtitle')} onRefresh={reload}
      actions={<Button icon={<Print20Regular />} onClick={() => window.print()}>{t('common.print')}</Button>} />
  );
  if (!data) return <>{header}{error ? <ErrorState error={error} onRetry={reload} /> : loading && <Section><LoadingBlock rows={8} /></Section>}</>;

  const { metrics, blockReasons, remediations } = data;
  const latest = metrics.at(-1);
  const reasonTitle = (code: string) => t(`reasonTitles.${code}`, undefined, code);
  const seriesLabel = (key: string) => t(`reports.series.${key}`);
  const summary = latest ? t('reports.chartSummary', {
    from: date(metrics[0].date), to: date(latest.date),
    values: SERIES.map((s) => `${seriesLabel(s.key)} ${number(latest[s.key])}`).join(', '),
  }) : '';

  const exportMetrics = () => downloadCsv(`exlic-progress-${today}.csv`, toCsv(
    [t('reports.date'), ...SERIES.map((s) => seriesLabel(s.key)), t('states.Blocked')],
    metrics.map((m: Metric) => [m.date, ...SERIES.map((s) => m[s.key]), m.blocked])));
  const exportReasons = () => downloadCsv(`exlic-block-reasons-${today}.csv`, toCsv(
    [t('reports.reason'), 'Code', t('reports.users')],
    blockReasons.map((r) => [reasonTitle(r.code), r.code, r.count])));
  const exportHistory = () => downloadCsv(`exlic-remediation-${today}.csv`, toCsv(
    [t('activity.time'), t('activity.target'), t('activity.action'), t('activity.result'), t('activity.actor'), t('activity.details')],
    remediations.map((e) => [e.timeUtc, e.targetUpn, t(`audit.${e.action}`, undefined, e.action), e.result, e.actor, e.details])));

  return (
    <>
      {header}
      <p className="print-only">{t('reports.generated', { date: dateTime(new Date().toISOString()) })}</p>
      {error && <ErrorState error={error} onRetry={reload} />}

      <Section title={t('reports.progress')} actions={metrics.length > 0 && exportButton(t('reports.exportMetrics'), exportMetrics)}>
        {metrics.length ? (
          <>
            <LineChart key={lang} dates={metrics.map((m) => m.date)} summary={summary}
              series={SERIES.map((s) => ({ key: s.key, color: s.color, label: seriesLabel(s.key), values: metrics.map((m) => m[s.key]) }))} />
            <details className="no-print">
              <summary>{t('reports.showData')}</summary>
              <TableScroll label={t('reports.progress')}>
                <Table size="extra-small" aria-label={t('reports.progress')}>
                  <TableHeader>
                    <TableRow>
                      <TableHeaderCell>{t('reports.date')}</TableHeaderCell>
                      {SERIES.map((s) => <TableHeaderCell key={s.key}>{seriesLabel(s.key)}</TableHeaderCell>)}
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {[...metrics].reverse().map((m) => (
                      <TableRow key={m.date}>
                        <TableCell>{date(m.date)}</TableCell>
                        {SERIES.map((s) => <TableCell key={s.key}>{number(m[s.key])}</TableCell>)}
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </TableScroll>
            </details>
          </>
        ) : <p className="muted">{t('reports.noMetrics')}</p>}
      </Section>

      <Section title={t('reports.blockReasons')} actions={blockReasons.length > 0 && exportButton(t('reports.exportReasons'), exportReasons)}>
        {blockReasons.length
          ? <BarList label={t('reports.blockReasons')} items={blockReasons.map((r) => ({ key: r.code, label: reasonTitle(r.code), value: r.count, color: 4 }))} />
          : <p className="muted">{t('reports.noBlocks')}</p>}
      </Section>

      <Section title={t('reports.remediations')} actions={remediations.length > 0 && exportButton(t('reports.exportRemediations'), exportHistory)}>
        {remediations.length ? (
          <TableScroll label={t('reports.remediations')}>
            <Table aria-label={t('reports.remediations')} size="small">
              <TableHeader>
                <TableRow>
                  <TableHeaderCell style={{ width: 150 }}>{t('activity.time')}</TableHeaderCell>
                  <TableHeaderCell style={{ width: '22%' }}>{t('activity.target')}</TableHeaderCell>
                  <TableHeaderCell style={{ width: '18%' }}>{t('activity.action')}</TableHeaderCell>
                  <TableHeaderCell style={{ width: 100 }}>{t('activity.result')}</TableHeaderCell>
                  <TableHeaderCell>{t('activity.details')}</TableHeaderCell>
                </TableRow>
              </TableHeader>
              <TableBody>
                {remediations.map((e) => (
                  <TableRow key={e.id}>
                    <TableCell>{dateTime(e.timeUtc)}</TableCell>
                    <TableCell><Ltr>{e.targetUpn}</Ltr></TableCell>
                    <TableCell>{t(`audit.${e.action}`, undefined, e.action)}</TableCell>
                    <TableCell><ResultBadge result={e.result} /></TableCell>
                    <TableCell><bdi className="small">{e.details}</bdi></TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </TableScroll>
        ) : <p className="muted">{t('reports.noRemediations')}</p>}
      </Section>
    </>
  );
}
