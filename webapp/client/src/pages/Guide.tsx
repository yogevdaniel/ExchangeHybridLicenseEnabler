// Explains the app to someone who never read the documentation. All text is in the guide section of the translations.
import { useEffect, useState, type ReactNode } from 'react';
import { Field, SearchBox } from '@fluentui/react-components';
import { ROLES, STATES, type Settings } from '../../../shared/types.ts';
import { useQuery } from '../api.ts';
import { EmptyState, PageHeader, Section, StateBadge } from '../components/common.tsx';
import { NAV } from '../components/Layout.tsx';
import { GUIDE_SETTINGS, SettingGuide, useGuideText } from '../components/SettingGuide.tsx';
import { GUIDE_ENTRIES, GUIDE_REASONS, searchGuide, type GuideSection } from '../guide.ts';
import { useI18n } from '../prefs.tsx';
import { RouterLink, useLocation } from '../router.tsx';

export default function GuidePage() {
  const { t, lang } = useI18n();
  const text = useGuideText();
  const { hash } = useLocation();
  const { data: settings } = useQuery<Settings>('/settings');
  const [term, setTerm] = useState('');
  const query = term.trim();
  const matches = searchGuide(lang, query);
  const shown = (section: GuideSection, id: string) => matches === null || matches.has(`${section}.${id}`);

  // Search results can hide the target, so a link into the guide clears the search first.
  useEffect(() => setTerm(''), [hash]);
  useEffect(() => {
    const target = hash ? document.getElementById(hash) : null;
    if (!target) return;
    target.focus({ preventScroll: true });
    target.scrollIntoView();
  }, [hash, lang]);

  const entries = (section: 'overview' | 'never' | 'problems' | 'glossary') =>
    GUIDE_ENTRIES[section].filter((id) => shown(section, id)).map((id) => (
      <Entry key={id} id={`${section}-${id}`} title={text(`${section}.${id}.title`)}><p>{text(`${section}.${id}.body`)}</p></Entry>
    ));
  const steps = (section: 'flow' | 'start') => {
    const items = GUIDE_ENTRIES[section].filter((id) => shown(section, id));
    return items.length > 0 && (
      <ol className={`guide-${section}`}>
        {items.map((id) => (
          <li key={id}><h3>{text(`${section}.${id}.title`)}</h3><p>{text(`${section}.${id}.body`)}</p></li>
        ))}
      </ol>
    );
  };

  const content: Record<GuideSection, ReactNode> = {
    overview: entries('overview'),
    flow: steps('flow'),
    never: entries('never'),
    start: steps('start'),
    settings: GUIDE_SETTINGS.filter((id) => shown('settings', id)).map((id) => (
      <Entry key={id} id={id} title={t(`settings.${id}`)}><SettingGuide name={id} current={settings} /></Entry>
    )),
    pages: NAV.filter((n) => shown('pages', n.key)).map((n) => (
      <Entry key={n.key} id={`pages-${n.key}`} title={t(`nav.${n.key}`)}><p>{text(`pages.${n.key}`)}</p></Entry>
    )),
    roles: ROLES.filter((r) => shown('roles', r)).map((r) => (
      <Entry key={r} id={`roles-${r}`} title={t(`roles.${r}`)}><p>{text(`roles.${r}`)}</p></Entry>
    )),
    states: STATES.filter((s) => shown('states', s)).map((s) => (
      <Entry key={s} id={`states-${s}`} title={<StateBadge state={s} />}><p>{text(`states.${s}`)}</p></Entry>
    )),
    problems: entries('problems'),
    reasons: GUIDE_REASONS.filter((r) => shown('reasons', r)).map((r) => (
      <Entry key={r} id={`reasons-${r}`} title={t(`reasonTitles.${r}`)}>
        <p>{t(`reasons.${r}.message`, { 0: '…' })}</p>
        <p className="muted">{t(`reasons.${r}.fix`)}</p>
      </Entry>
    )),
    glossary: entries('glossary'),
  };
  const sections = (Object.keys(content) as GuideSection[]).filter((s) => {
    const body = content[s];
    return Array.isArray(body) ? body.length > 0 : !!body;
  });

  return (
    <>
      <PageHeader title={t('guide.title')} subtitle={t('guide.subtitle')} />
      <Section>
        <div className="stack">
          <Field label={t('guide.search')}>
            <SearchBox value={term} onChange={(_, d) => setTerm(d.value)} />
          </Field>
          <nav aria-label={t('guide.contents')}>
            <ul className="guide-contents">
              {sections.map((s) => <li key={s}><RouterLink to={`/guide#${s}`}>{t(`guide.sections.${s}`)}</RouterLink></li>)}
            </ul>
          </nav>
        </div>
      </Section>
      <div role="status" className={sections.length ? 'visually-hidden' : undefined}>
        {!sections.length && <Section><EmptyState title={t('guide.noMatch', { text: query })} /></Section>}
      </div>
      {sections.map((s) => (
        <section key={s} id={s} tabIndex={-1} className="card guide-section" aria-label={t(`guide.sections.${s}`)}>
          <div className="card-header"><h2>{t(`guide.sections.${s}`)}</h2></div>
          {s === 'settings' && <p className="muted">{t('guide.settingsIntro')}</p>}
          <div className={s === 'overview' || s === 'settings' ? 'stack' : 'guide-grid'}>{content[s]}</div>
        </section>
      ))}
    </>
  );
}

function Entry({ id, title, children }: { id: string; title: ReactNode; children: ReactNode }) {
  return <article id={id} tabIndex={-1} className="guide-entry"><h3>{title}</h3>{children}</article>;
}
