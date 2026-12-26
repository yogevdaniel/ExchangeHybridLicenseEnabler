import { useEffect, useRef, useState, type ReactNode } from 'react';
import {
  Avatar, Badge, Button, DrawerBody, DrawerHeader, DrawerHeaderTitle, Menu, MenuDivider, MenuItem, MenuItemRadio,
  MenuList, MenuPopover, MenuTrigger, OverlayDrawer, Tooltip,
} from '@fluentui/react-components';
import {
  BookQuestionMark20Regular, ClipboardTaskListLtr20Regular, DataPie20Regular, DataTrending20Regular, Dismiss20Regular, History20Regular,
  LocalLanguage20Regular, Mail20Filled, Navigation20Regular, People20Regular, Play20Regular, RocketRegular,
  Settings20Regular, SignOut20Regular, WeatherMoon20Regular, WeatherSunny20Regular, Wrench20Regular,
} from '@fluentui/react-icons';
import type { Language, Role, ThemePref } from '../../../shared/types.ts';
import { useApp, useCan } from '../api.ts';
import { useI18n, useMediaQuery, usePrefs } from '../prefs.tsx';
import { RouterLink, useLocation } from '../router.tsx';

export const NAV: { path: string; key: string; icon: ReactNode; role?: Role; setup?: boolean; always?: boolean }[] = [
  { path: '/setup', key: 'setup', icon: <Wrench20Regular />, role: 'Admin', setup: true },
  { path: '/', key: 'dashboard', icon: <DataPie20Regular /> },
  { path: '/users', key: 'users', icon: <People20Regular /> },
  { path: '/rollout', key: 'rollout', icon: <RocketRegular />, role: 'Operator' },
  { path: '/review', key: 'review', icon: <ClipboardTaskListLtr20Regular /> },
  { path: '/run', key: 'run', icon: <Play20Regular />, role: 'Operator' },
  { path: '/activity', key: 'activity', icon: <History20Regular /> },
  { path: '/reports', key: 'reports', icon: <DataTrending20Regular /> },
  { path: '/settings', key: 'settings', icon: <Settings20Regular /> },
  { path: '/guide', key: 'guide', icon: <BookQuestionMark20Regular />, always: true },
];

const COLLAPSE_KEY = 'exlic.nav';

function NavList({ collapsed, onNavigate }: { collapsed?: boolean; onNavigate?: () => void }) {
  const { t } = useI18n();
  const can = useCan();
  const { path } = useLocation();
  const { me } = useApp();
  return (
    <ul className="nav-list">
      {NAV.filter((n) => (!n.role || can(n.role)) && (n.always || !!n.setup === !me.setupCompleted)).map((item) => {
        const current = item.path === '/' ? path === '/' : path.startsWith(item.path);
        const link = (
          <RouterLink to={item.path} aria-current={current ? 'page' : undefined} onClick={onNavigate}>
            <span aria-hidden="true">{item.icon}</span>
            <span className="nav-text">{t(`nav.${item.key}`)}</span>
          </RouterLink>
        );
        return (
          <li key={item.path}>
            {collapsed
              ? <Tooltip content={t(`nav.${item.key}`)} relationship="inaccessible" positioning="after">{link}</Tooltip>
              : link}
          </li>
        );
      })}
    </ul>
  );
}

function HeaderMenus() {
  const { t, lang } = useI18n();
  const { theme, dark, setTheme, setLang } = usePrefs();
  const { me, session } = useApp();
  return (
    <>
      {session.devMode && <Badge appearance="outline" color="warning" className="no-print">{t('header.devMode')}</Badge>}
      <Menu checkedValues={{ theme: [theme] }} onCheckedValueChange={(_, d) => setTheme(d.checkedItems[0] as ThemePref)}>
        <MenuTrigger disableButtonEnhancement>
          <Button appearance="subtle" icon={dark ? <WeatherMoon20Regular /> : <WeatherSunny20Regular />} aria-label={t('header.theme')} />
        </MenuTrigger>
        <MenuPopover>
          <MenuList>
            {(['system', 'light', 'dark'] as const).map((value) => (
              <MenuItemRadio key={value} name="theme" value={value}>
                {t(value === 'system' ? 'header.themeSystem' : value === 'light' ? 'header.themeLight' : 'header.themeDark')}
              </MenuItemRadio>
            ))}
          </MenuList>
        </MenuPopover>
      </Menu>
      <Menu checkedValues={{ lang: [lang] }} onCheckedValueChange={(_, d) => setLang(d.checkedItems[0] as Language)}>
        <MenuTrigger disableButtonEnhancement>
          <Button appearance="subtle" icon={<LocalLanguage20Regular />} aria-label={t('header.language')} />
        </MenuTrigger>
        <MenuPopover>
          <MenuList>
            <MenuItemRadio name="lang" value="en" lang="en">English</MenuItemRadio>
            <MenuItemRadio name="lang" value="he" lang="he">עברית</MenuItemRadio>
          </MenuList>
        </MenuPopover>
      </Menu>
      <Menu>
        <MenuTrigger disableButtonEnhancement>
          <Button appearance="subtle" aria-label={`${t('header.account')}: ${me.name}`}
            icon={<Avatar name={me.name} size={28} color="colorful" />} />
        </MenuTrigger>
        <MenuPopover>
          <div style={{ padding: '6px 10px' }}>
            <div><strong>{me.name}</strong></div>
            <div className="small muted"><bdi dir="ltr">{me.upn}</bdi></div>
            <Badge appearance="tint">{t(`roles.${me.role}`)}</Badge>
          </div>
          <MenuDivider />
          <MenuList>
            <MenuItem icon={<SignOut20Regular className="flip-rtl" />} onClick={session.signOut}>{t('header.signOut')}</MenuItem>
          </MenuList>
        </MenuPopover>
      </Menu>
    </>
  );
}

export function Layout({ children }: { children: ReactNode }) {
  const { t } = useI18n();
  const mobile = useMediaQuery('(max-width: 768px)');
  const { path } = useLocation();
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [collapsed, setCollapsed] = useState(() => localStorage.getItem(COLLAPSE_KEY) === 'collapsed');
  const main = useRef<HTMLElement>(null);
  const section = path.split('/')[1] ?? '';
  const previousSection = useRef(section);

  const page = NAV.find((n) => n.path === `/${section}`);
  useEffect(() => {
    document.title = `${page ? t(`nav.${page.key}`) : t('app.name')} · ${t('app.shortName')}`;
  }, [page, t]);

  // Move focus to the new page for keyboard and screen reader users.
  useEffect(() => {
    if (previousSection.current !== section) {
      previousSection.current = section;
      main.current?.focus();
      // A link to a part of the page scrolls there itself.
      if (!window.location.hash) window.scrollTo(0, 0);
    }
  }, [section]);

  const toggle = () => {
    if (mobile) setDrawerOpen((o) => !o);
    else {
      setCollapsed((c) => {
        localStorage.setItem(COLLAPSE_KEY, c ? 'expanded' : 'collapsed');
        return !c;
      });
    }
  };

  return (
    <div className="app">
      <a className="skip" href="#main" onClick={(e) => { e.preventDefault(); main.current?.focus(); }}>{t('app.skip')}</a>
      <header className="topbar">
        <Button appearance="subtle" icon={<Navigation20Regular />} aria-label={t('nav.toggle')}
          aria-expanded={mobile ? drawerOpen : !collapsed} onClick={toggle} />
        <RouterLink to="/" className="brand" aria-label={t('app.name')}>
          <span className="brand-mark" aria-hidden="true"><Mail20Filled /></span>
          <span className="full">{t('app.name')}</span>
          <span className="short">{t('app.shortName')}</span>
        </RouterLink>
        <span className="spacer" />
        <HeaderMenus />
      </header>
      <div className="shell">
        {mobile ? (
          <OverlayDrawer position="start" open={drawerOpen} onOpenChange={(_, d) => setDrawerOpen(d.open)}>
            <DrawerHeader>
              <DrawerHeaderTitle action={<Button appearance="subtle" icon={<Dismiss20Regular />} aria-label={t('nav.close')} onClick={() => setDrawerOpen(false)} />}>
                {t('app.shortName')}
              </DrawerHeaderTitle>
            </DrawerHeader>
            <DrawerBody>
              <nav aria-label={t('nav.label')}><NavList onNavigate={() => setDrawerOpen(false)} /></nav>
            </DrawerBody>
          </OverlayDrawer>
        ) : (
          <nav className={`sidebar ${collapsed ? 'collapsed' : ''}`} aria-label={t('nav.label')}>
            <NavList collapsed={collapsed} />
          </nav>
        )}
        <main id="main" ref={main} tabIndex={-1}>
          <div className="page">{children}</div>
        </main>
      </div>
    </div>
  );
}
