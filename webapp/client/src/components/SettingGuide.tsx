// Explains one setting. Used by the guide page and by the help button next to each field.
import type { ReactNode } from 'react';
import { Button, Popover, PopoverSurface, PopoverTrigger } from '@fluentui/react-components';
import { Info16Regular } from '@fluentui/react-icons';
import { DEFAULT_SETTINGS, ENGINE_LIMITS, RANGES, type NumericKey } from '../../../shared/settings.ts';
import type { Settings } from '../../../shared/types.ts';
import { useApp } from '../api.ts';
import { useI18n } from '../prefs.tsx';
import { RouterLink } from '../router.tsx';

export const GUIDE_SETTINGS = [
  'mode', 'scheduleEnabled', 'days', 'time', 'timeZone', 'batchSize', 'maxPerDay', 'observationHours',
  'protectedIntervalHours', 'circuitBreakerThreshold', 'remediationTimeoutHours', 'treatOrgRetentionAsHold',
  'theme', 'language', 'group', 'sku', 'monitorInterval',
] as const;
export type GuideSetting = (typeof GUIDE_SETTINGS)[number];

const PARTS = ['higher', 'lower', 'advice', 'example'] as const;

/** Guide text with the engine's fixed limits filled in. */
export function useGuideText() {
  const { t } = useI18n();
  return (key: string) => t(`guide.${key}`, ENGINE_LIMITS, '');
}

function useSettingValue() {
  const { t, number, weekday } = useI18n();
  const onOff = (v: boolean) => t(v ? 'setup.on' : 'setup.off');
  return (name: GuideSetting, s: Settings): string => {
    switch (name) {
      case 'mode': return t(`modes.${s.mode}`);
      case 'scheduleEnabled': return onOff(s.addSchedule.enabled);
      case 'days': return s.addSchedule.days.map((d) => weekday(d)).join(', ');
      case 'time': return s.addSchedule.time;
      case 'timeZone': return s.addSchedule.timeZone;
      case 'treatOrgRetentionAsHold': return onOff(s.treatOrgRetentionAsHold);
      case 'theme': return t({ system: 'header.themeSystem', light: 'header.themeLight', dark: 'header.themeDark' }[s.theme]);
      case 'language': return s.language === 'he' ? 'עברית' : 'English';
      case 'group': return s.groupName;
      case 'sku': return s.skuPartNumber;
      case 'monitorInterval': return number(s.monitorIntervalMinutes);
      default: return number(s[name]);
    }
  };
}

export function SettingGuide({ name, current }: { name: GuideSetting; current?: Settings }) {
  const { t, number } = useI18n();
  const text = useGuideText();
  const value = useSettingValue();
  const range = name in RANGES ? RANGES[name as NumericKey] : null;
  const usual = name === 'group' || name === 'sku' ? t('guide.setAtDeployment')
    : name === 'timeZone' ? t('guide.browserTimeZone') : value(name, DEFAULT_SETTINGS);
  const facts: [string, ReactNode][] = [[t('guide.default'), usual]];
  if (range) facts.push([t('guide.range'), t('guide.rangeText', { min: number(range[0]), max: number(range[1]) })]);
  if (current) facts.push([t('guide.current'), value(name, current) || t('common.notAvailable')]);
  return (
    <div className="setting-guide">
      <p>{text(`settings.${name}.what`)}</p>
      <dl className="facts">
        {facts.map(([label, v]) => <div key={label} style={{ display: 'contents' }}><dt>{label}</dt><dd><bdi>{v}</bdi></dd></div>)}
        {PARTS.map((part) => {
          const body = text(`settings.${name}.${part}`);
          return body && <div key={part} style={{ display: 'contents' }}><dt>{t(`guide.${part}`)}</dt><dd>{body}</dd></div>;
        })}
      </dl>
    </div>
  );
}

export function GuideButton({ name }: { name: GuideSetting }) {
  const { t } = useI18n();
  const { me } = useApp();
  const label = t(`settings.${name}`);
  return (
    <Popover trapFocus withArrow>
      <PopoverTrigger disableButtonEnhancement>
        <Button type="button" appearance="transparent" size="small" className="guide-button" icon={<Info16Regular />} aria-label={t('guide.about', { name: label })} />
      </PopoverTrigger>
      <PopoverSurface className="guide-popover" aria-label={label}>
        <h3>{label}</h3>
        <SettingGuide name={name} />
        {/* Leaving First Setup would lose the choices made so far. */}
        {me.setupCompleted && <RouterLink to={`/guide#${name}`}>{t('guide.open')}</RouterLink>}
      </PopoverSurface>
    </Popover>
  );
}

export function FieldHint({ name }: { name: GuideSetting }) {
  const { t } = useI18n();
  return <>{t(`fieldHelp.${name}`)} <GuideButton name={name} /></>;
}
