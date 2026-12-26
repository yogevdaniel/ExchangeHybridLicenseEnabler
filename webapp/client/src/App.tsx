import { lazy, Suspense, useCallback, useEffect, useMemo, useState } from 'react';
import { Button, Spinner } from '@fluentui/react-components';
import type { Me, Settings } from '../../shared/types.ts';
import { ApiError, AppContext, createApi, useApp, type Session } from './api.ts';
import { EmptyState, Rich, Ltr } from './components/common.tsx';
import { Layout } from './components/Layout.tsx';
import { useI18n, usePrefs } from './prefs.tsx';
import { RequestsProvider } from './requests.tsx';
import { navigate, RouterLink, useLocation } from './router.tsx';

const Dashboard = lazy(() => import('./pages/Dashboard.tsx'));
const Users = lazy(() => import('./pages/Users.tsx'));
const Rollout = lazy(() => import('./pages/Rollout.tsx'));
const Review = lazy(() => import('./pages/Review.tsx'));
const Run = lazy(() => import('./pages/Run.tsx'));
const Activity = lazy(() => import('./pages/Activity.tsx'));
const Reports = lazy(() => import('./pages/Reports.tsx'));
const SettingsPage = lazy(() => import('./pages/Settings.tsx'));
const Setup = lazy(() => import('./pages/Setup.tsx'));
const Guide = lazy(() => import('./pages/Guide.tsx'));

function Page() {
  const { path } = useLocation();
  const { t } = useI18n();
  const { me } = useApp();
  const [, section = '', id] = path.split('/');
  // Until First Setup is done, only it (for Admins) and the guide are available.
  const gated = !me.setupCompleted && section !== 'guide';
  useEffect(() => {
    if (gated && me.role === 'Admin' && section !== 'setup') navigate('/setup', { replace: true });
  }, [gated, me.role, section]);
  if (gated) return me.role === 'Admin' ? <Setup /> : <EmptyState title={t('setup.waiting')} action={<RouterLink to="/guide">{t('nav.guide')}</RouterLink>} />;
  switch (section) {
    case 'guide': return <Guide />;
    case '':
    case 'setup': return <Dashboard />;
    case 'users': return <Users userId={id} />;
    case 'rollout': return <Rollout />;
    case 'review': return <Review />;
    case 'run': return <Run />;
    case 'activity': return <Activity />;
    case 'reports': return <Reports />;
    case 'settings': return <SettingsPage />;
    default:
      return <EmptyState title={t('errors.notFound')} action={<RouterLink to="/">{t('nav.dashboard')}</RouterLink>} />;
  }
}

export function App({ session }: { session: Session }) {
  const api = useMemo(() => createApi(session), [session]);
  const { t } = useI18n();
  const { applyDefaults } = usePrefs();
  const [me, setMe] = useState<Me>();
  const [error, setError] = useState<ApiError>();
  const [revision, setRevision] = useState(0);
  const refreshAll = useCallback(() => setRevision((r) => r + 1), []);

  const load = useCallback(() => {
    setError(undefined);
    return api.get<Me>('/me').then((next) => { setMe(next); return next; }, (e: unknown) => {
      setError(e instanceof ApiError ? e : new ApiError(0, 'internal', String(e)));
      return undefined;
    });
  }, [api]);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (me) api.get<Settings>('/settings').then((s) => applyDefaults(s.theme, s.language), () => undefined);
  }, [api, me, applyDefaults]);

  if (error) {
    const noAccess = error.code === 'noAccess';
    return (
      <div className="center-screen">
        <main className="card">
          <h1>{t(noAccess ? 'auth.noAccessTitle' : 'auth.errorTitle')}</h1>
          <p>{noAccess ? t('auth.noAccessBody') : t(`errors.${error.code}`, undefined, t('errors.internal'))}</p>
          {noAccess && <SignedInAs session={session} />}
          <div className="row">
            <Button onClick={load}>{t('common.retry')}</Button>
            <Button appearance="primary" onClick={session.signOut}>{t('header.signOut')}</Button>
          </div>
        </main>
      </div>
    );
  }
  if (!me) {
    return <div className="center-screen"><Spinner label={t('app.loading')} /></div>;
  }
  return (
    <AppContext value={{ api, me, session, revision, refreshAll, reloadMe: load }}>
      <RequestsProvider>
        <Layout>
          <Suspense fallback={<Spinner label={t('app.loading')} />}>
            <Page />
          </Suspense>
        </Layout>
      </RequestsProvider>
    </AppContext>
  );
}

/** Shows which account was rejected. */
function SignedInAs({ session }: { session: Session }) {
  const { t } = useI18n();
  const [upn, setUpn] = useState('');
  useEffect(() => {
    session.getToken().then((token) => {
      try {
        const claims = JSON.parse(atob(token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')));
        setUpn(claims.preferred_username ?? '');
      } catch {
        setUpn('');
      }
    }, () => undefined);
  }, [session]);
  return upn ? <p className="muted small"><Rich text={t('auth.signedInAs')} values={{ upn: <Ltr>{upn}</Ltr> }} /></p> : null;
}
