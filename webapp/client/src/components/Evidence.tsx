import type { Evidence as EvidenceData } from '../../../shared/types.ts';
import { useI18n } from '../prefs.tsx';
import { Ltr } from './common.tsx';

export function Evidence({ evidence }: { evidence: EvidenceData }) {
  const { t, dateTime, number } = useI18n();
  const na = t('common.notAvailable');
  const guid = (g?: string) => (g ? <Ltr className="mono">{g}</Ltr> : na);
  const hold = (h: string) => {
    const [name, id] = h.split(/:(.*)/s);
    return <>{t(`holds.${name}`, undefined, name)}{id && <> (<Ltr className="mono">{id}</Ltr>)</>}</>;
  };
  const list = (items: React.ReactNode[]) => (items.length
    ? <ul style={{ margin: 0, paddingInlineStart: 18 }}>{items.map((item, i) => <li key={i}>{item}</li>)}</ul>
    : t('common.none'));
  const count = (n?: number | null) => (typeof n === 'number' ? number(n) : na);

  return (
    <dl className="facts">
      <dt>{t('evidence.captured')}</dt><dd>{dateTime(evidence.capturedUtc)}</dd>
      <dt>{t('evidence.baselineGuid')}</dt><dd>{guid(evidence.baselineGuid)}</dd>
      <dt>{t('evidence.currentGuid')}</dt><dd>{guid(evidence.currentGuid)}</dd>
      <dt>{t('evidence.userItems')}</dt><dd><strong>{count(evidence.userItems)}</strong></dd>
      <dt>{t('evidence.itemCount')}</dt><dd>{count(evidence.itemCount)}</dd>
      <dt>{t('evidence.size')}</dt><dd>{evidence.size ? <Ltr>{evidence.size}</Ltr> : na}</dd>
      <dt>{t('evidence.folders')}</dt><dd>{list(evidence.folders.map((f) => <Ltr>{f}</Ltr>))}</dd>
      <dt>{t('evidence.holds')}</dt><dd>{list(evidence.holds.map(hold))}</dd>
      {!!evidence.softDeleted?.length && (
        <>
          <dt>{t('evidence.softDeleted')}</dt>
          <dd>{list(evidence.softDeleted.map((m) => <>{guid(m.exchangeGuid)}{m.holds.length > 0 && <> ({m.holds.join(', ')})</>}</>))}</dd>
        </>
      )}
      <dt>{t('evidence.licenseSources')}</dt><dd>{list(evidence.licenseSources.map((s) => <Ltr className="small">{s}</Ltr>))}</dd>
      <dt>{t('evidence.migration')}</dt><dd>{evidence.migration ? <Ltr>{evidence.migration}</Ltr> : t('common.none')}</dd>
      {evidence.errors.length > 0 && <><dt>{t('evidence.errors')}</dt><dd>{list(evidence.errors.map((e) => <bdi>{e}</bdi>))}</dd></>}
    </dl>
  );
}
