import { useEffect, useMemo, useState } from 'react';
import { Input } from '@fluentui/react-components';
import { Search20Regular } from '@fluentui/react-icons';
import { PageHeader, Section } from '../components/common.tsx';
import { FLOW, guideSections } from '../guide/content.ts';
import { useI18n } from '../prefs.tsx';
import { useLocation } from '../router.tsx';

export default function GuidePage() {
  const { t, lang } = useI18n();
  const { hash } = useLocation();
  const [search, setSearch] = useState('');
  const sections = useMemo(() => guideSections(lang), [lang]);
  const needle = search.trim().toLocaleLowerCase();
  const shown = needle
    ? sections.map((s) => ({ ...s, entries: s.entries.filter((e) => [e.title, ...e.lines].join(' ').toLocaleLowerCase().includes(needle)) }))
      .filter((s) => s.entries.length)
    : sections;

  useEffect(() => setSearch(''), [hash]);
  // Settings pages link here with #key, so scroll to the entry and move focus to it.
  useEffect(() => {
    const target = hash && document.getElementById(hash.slice(1));
    if (!target) return;
    target.scrollIntoView({ block: 'start' });
    target.focus({ preventScroll: true });
  }, [hash]);

  return (
    <>
      <PageHeader title={t('guide.title')} subtitle={t('guide.subtitle')} />
      <Input type="search" contentBefore={<Search20Regular />} aria-label={t('guide.search')} placeholder={t('guide.search')}
        value={search} onChange={(_, d) => setSearch(d.value)} />
      <nav className="guide-toc" aria-label={t('guide.toc')}>
        <ul>{shown.map((s) => <li key={s.id}><a href={`#${s.id}`}>{s.title}</a></li>)}</ul>
      </nav>
      {!shown.length && <p role="status" className="muted">{t('guide.noResults')}</p>}
      <div className="stack guide">
        {shown.map((s) => (
          <div key={s.id} id={s.id} tabIndex={-1}>
            <Section title={s.title}>
              {s.kind === 'diagram' && (
                <ol className="flow">{FLOW.map((k) => <li key={k}>{t(`guide.how.${k}`)}</li>)}</ol>
              )}
              {s.kind === 'list'
                ? <ul>{s.entries.map((e) => <li key={e.id} id={e.id}>{e.lines[0]}</li>)}</ul>
                : s.entries.map((e) => (
                  <article key={e.id} id={e.id} tabIndex={-1}>
                    {e.title && <h3>{e.title}</h3>}
                    {e.lines.map((line, i) => <p key={i}>{line}</p>)}
                  </article>
                ))}
            </Section>
          </div>
        ))}
      </div>
    </>
  );
}
