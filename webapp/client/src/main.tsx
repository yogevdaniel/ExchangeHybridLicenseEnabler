import { StrictMode, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { Button, FluentProvider, webDarkTheme, webLightTheme } from '@fluentui/react-components';
import { App } from './App.tsx';
import { createMsal, devSession, EntraApp, type AuthConfig } from './auth.tsx';
import { PrefsProvider, useI18n, usePrefs } from './prefs.tsx';
import './styles.css';

function Theme({ children }: { children: ReactNode }) {
  const { dark, lang } = usePrefs();
  return (
    <FluentProvider theme={dark ? webDarkTheme : webLightTheme} dir={lang === 'he' ? 'rtl' : 'ltr'} style={{ minHeight: '100%' }}>
      {children}
    </FluentProvider>
  );
}

function StartError() {
  const { t } = useI18n();
  return (
    <div className="center-screen">
      <main className="card">
        <h1>{t('auth.startErrorTitle')}</h1>
        <p>{t('errors.network')}</p>
        <Button appearance="primary" onClick={() => window.location.reload()}>{t('common.retry')}</Button>
      </main>
    </div>
  );
}

const root = createRoot(document.getElementById('root')!);
const render = (content: ReactNode) => root.render(
  <StrictMode>
    <PrefsProvider>
      <Theme>{content}</Theme>
    </PrefsProvider>
  </StrictMode>,
);

async function start() {
  const res = await fetch('/api/auth-config');
  if (!res.ok) throw new Error(`auth-config ${res.status}`);
  const config = (await res.json()) as AuthConfig;
  if (config.devAuth) {
    render(<App session={devSession(config.defaultRole)} />);
  } else {
    const msal = await createMsal(config);
    render(<EntraApp msal={msal} scope={config.scope!} />);
  }
}

start().catch((error) => {
  console.error(error);
  render(<StartError />);
});
