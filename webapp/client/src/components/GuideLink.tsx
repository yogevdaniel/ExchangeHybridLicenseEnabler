import { Info16Regular } from '@fluentui/react-icons';
import { FIELD_ANCHORS } from '../guide/content.ts';
import { useI18n } from '../prefs.tsx';
import { RouterLink } from '../router.tsx';

export function GuideLink({ field }: { field: keyof typeof FIELD_ANCHORS }) {
  const { t } = useI18n();
  return (
    <RouterLink to={`/guide#${FIELD_ANCHORS[field]}`} className="guide-link" aria-label={t('guide.about', { name: t(`settings.${field}`) })}>
      <Info16Regular />
    </RouterLink>
  );
}

/** A field hint with its Guide link. */
export function Help({ field }: { field: keyof typeof FIELD_ANCHORS }) {
  const { t } = useI18n();
  return <>{t(`fieldHelp.${field}`)} <GuideLink field={field} /></>;
}
