// Production entry point, bundled by scripts\build.mjs into dist\server.js.
import path from 'node:path';
import { createApp } from './app.ts';
import { createEntraVerifier, SCOPE_NAME } from './auth.ts';
import { createCredential, createDirectory, createJobs, createTableStore } from './azure.ts';

declare const __APP_VERSION__: string;

function required(name: string): string {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Missing environment variable ${name}`);
  return value;
}

const tenantId = required('TENANT_ID');
const clientId = required('CLIENT_ID');
const automationAccountId = required('AUTOMATION_ACCOUNT_ID');
if (!/^\/subscriptions\/[^/]+\/resourceGroups\/[^/]+\/providers\/Microsoft\.Automation\/automationAccounts\/[^/?#]+$/i.test(automationAccountId)) {
  throw new Error('AUTOMATION_ACCOUNT_ID must be the Automation account resource id');
}

const credential = createCredential();
const app = createApp({
  verifyToken: createEntraVerifier(tenantId, clientId),
  store: createTableStore(required('STORAGE_ACCOUNT'), credential),
  jobs: createJobs(automationAccountId, process.env.RUNBOOK_NAME || 'Invoke-ExLicEngine', credential),
  directory: createDirectory(credential),
  authConfig: { tenantId, clientId, scope: `api://${clientId}/${SCOPE_NAME}` },
  version: __APP_VERSION__,
  alertsConfigured: process.env.ALERTS_CONFIGURED === 'true',
  publicDir: path.join(__dirname, 'public'),
});

const port = Number(process.env.PORT) || 8080;
app.listen(port, () => console.log(`ExLic web ${__APP_VERSION__} listening on port ${port}`));
