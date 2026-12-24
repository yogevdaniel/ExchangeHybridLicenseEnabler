// Local development server: in-memory data, fake sign-in and the Vite dev server for the client.
import { createServer } from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { RequestHandler } from 'express';
import { ROLES } from '../../shared/types.ts';
import { createApp } from './app.ts';
import type { VerifyToken } from './auth.ts';
import { seed } from './fake/data.ts';
import { createFakeDirectory, createFakeJobs } from './fake/services.ts';
import { MemoryTableStore } from './fake/store.ts';

if (process.env.WEBSITE_SITE_NAME || process.env.NODE_ENV === 'production') {
  throw new Error('The development server uses fake authentication and must never run in production.');
}

const webRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const port = Number(process.env.PORT) || 3000;
// DEV_STATIC=1 serves the built dist\public with the production security headers.
const serveBuild = process.env.DEV_STATIC === '1';

const verifyToken: VerifyToken = async (token) => {
  const role = token.startsWith('dev:') ? token.slice(4) : null;
  if (role === null) throw new Error('Not a development token');
  const name = `dev-${(role || 'none').toLowerCase()}`;
  return {
    oid: '99999999-9999-4999-8999-999999999999',
    upn: `${name}@contoso.com`,
    name: `Dev ${ROLES.find((r) => r === role) ?? 'user'}`,
    roles: ROLES.includes(role as never) ? [role] : [],
  };
};

const store = new MemoryTableStore();
seed(store);
const server = createServer();

let frontend: RequestHandler | undefined;
if (!serveBuild) {
  const { createServer: createViteServer } = await import('vite');
  const vite = await createViteServer({
    configFile: path.join(webRoot, 'client', 'vite.config.ts'),
    server: { middlewareMode: true, hmr: { server } },
    appType: 'spa',
  });
  frontend = vite.middlewares;
}

const app = createApp({
  verifyToken,
  store,
  jobs: createFakeJobs(store),
  directory: createFakeDirectory(),
  authConfig: { devAuth: true, defaultRole: process.env.DEV_ROLE || 'Admin' },
  version: 'dev',
  frontend,
  publicDir: serveBuild ? path.join(webRoot, 'dist', 'public') : undefined,
  csp: serveBuild,
});

server.on('request', app);
// Loopback only: anyone who can reach this server can claim any role.
server.listen(port, '127.0.0.1', () => {
  console.log(`ExLic dev server: http://127.0.0.1:${port}  (roles: ?role=Reader|Operator|Admin|None)`);
});
