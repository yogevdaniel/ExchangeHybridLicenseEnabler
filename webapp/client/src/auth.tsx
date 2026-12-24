// Entra ID sign-in (auth code + PKCE). The development server uses a fake token instead.
import { InteractionRequiredAuthError, PublicClientApplication } from '@azure/msal-browser';
import { MsalProvider, useIsAuthenticated, useMsal } from '@azure/msal-react';
import { useMemo } from 'react';
import { Button, Spinner } from '@fluentui/react-components';
import { App } from './App.tsx';
import type { Session } from './api.ts';
import { useI18n } from './prefs.tsx';

export interface AuthConfig {
  tenantId?: string;
  clientId?: string;
  scope?: string;
  devAuth?: boolean;
  defaultRole?: string;
}

const DEV_ROLE_KEY = 'exlic.devRole';

export function devSession(defaultRole = 'Admin'): Session {
  const fromUrl = new URLSearchParams(window.location.search).get('role');
  if (fromUrl) sessionStorage.setItem(DEV_ROLE_KEY, fromUrl);
  const role = sessionStorage.getItem(DEV_ROLE_KEY) ?? defaultRole;
  return {
    devMode: true,
    getToken: async () => `dev:${role}`,
    signOut: () => {
      sessionStorage.removeItem(DEV_ROLE_KEY);
      window.location.assign('/');
    },
  };
}

// Interactive sign-in returns to the app root, which the deployment registers as SPA redirect URI.
// Silent iframe renewal (a fallback once refresh tokens expire) needs MSAL v5's bridge page, which
// should be registered too; without it, MSAL times out and the user is redirected instead.
const appUrl = () => `${window.location.origin}/`;
const bridgeUrl = () => `${window.location.origin}/redirect.html`;
const NEEDS_REDIRECT = ['timed_out', 'redirect_bridge_empty_response', 'iframe_closed_prematurely'];

export async function createMsal(config: AuthConfig) {
  const msal = new PublicClientApplication({
    auth: {
      clientId: config.clientId!,
      authority: `https://login.microsoftonline.com/${config.tenantId}`,
      redirectUri: appUrl(),
      postLogoutRedirectUri: appUrl(),
    },
    cache: { cacheLocation: 'sessionStorage' },
  });
  await msal.initialize();
  const result = await msal.handleRedirectPromise();
  msal.setActiveAccount(result?.account ?? msal.getActiveAccount() ?? msal.getAllAccounts()[0] ?? null);
  return msal;
}

function Gate({ scope }: { scope: string }) {
  const { instance, inProgress } = useMsal();
  const authenticated = useIsAuthenticated();
  const { t } = useI18n();
  const signIn = () => instance.loginRedirect({ scopes: [scope] });

  const session = useMemo<Session>(() => ({
    devMode: false,
    async getToken() {
      const account = instance.getActiveAccount() ?? instance.getAllAccounts()[0];
      const request = { scopes: [scope], account: account ?? undefined };
      try {
        return (await instance.acquireTokenSilent({ ...request, redirectUri: bridgeUrl() })).accessToken;
      } catch (error) {
        if (error instanceof InteractionRequiredAuthError || NEEDS_REDIRECT.includes((error as { errorCode?: string }).errorCode ?? '')) {
          await instance.acquireTokenRedirect(request);
        }
        throw error;
      }
    },
    signOut: () => void instance.logoutRedirect({ account: instance.getActiveAccount() ?? undefined }),
  }), [instance, scope]);

  if (authenticated) return <App session={session} />;
  return (
    <div className="center-screen">
      <main className="card">
        <h1>{t('auth.signInTitle')}</h1>
        <p className="muted">{t('auth.signInBody')}</p>
        {inProgress === 'none'
          ? <Button appearance="primary" onClick={signIn}>{t('auth.signIn')}</Button>
          : <Spinner size="small" label={t('app.loading')} />}
      </main>
    </div>
  );
}

export function EntraApp({ msal, scope }: { msal: PublicClientApplication; scope: string }) {
  return (
    <MsalProvider instance={msal}>
      <Gate scope={scope} />
    </MsalProvider>
  );
}
