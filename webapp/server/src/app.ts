import path from 'node:path';
import express, { type NextFunction, type Request, type RequestHandler, type Response } from 'express';
import type { VerifyToken } from './auth.ts';
import { createApiRouter } from './api.ts';
import { createRepo, type TableStore } from './repo.ts';
import type { Directory, Jobs } from './services.ts';
import { clientIp, HttpError, rateLimit, securityHeaders } from './security.ts';

export interface AppDeps {
  verifyToken: VerifyToken;
  store: TableStore;
  jobs: Jobs;
  directory: Directory;
  /** Public settings the SPA needs before signing in. */
  authConfig: Record<string, unknown>;
  version: string;
  /** Whether deployment created email alerts. */
  alertsConfigured?: boolean;
  publicDir?: string;
  /** Development only: serves the client instead of publicDir. */
  frontend?: RequestHandler;
  csp?: boolean;
  now?: () => Date;
}

export function createApp(deps: AppDeps) {
  const now = deps.now ?? (() => new Date());
  const repo = createRepo(deps.store, now);
  const app = express();
  app.disable('x-powered-by');
  app.set('trust proxy', 1);
  app.use(securityHeaders(deps.csp ?? true));

  app.use('/api', (_req, res, next) => {
    res.setHeader('Cache-Control', 'no-store');
    next();
  }, rateLimit(600, clientIp), express.json({ limit: '100kb' }));

  app.get('/api/health', async (_req, res) => {
    let storage = true;
    try {
      await Promise.race([
        repo.ping(),
        new Promise((_, reject) => setTimeout(() => reject(new Error('timeout')), 5000).unref()),
      ]);
    } catch (error) {
      console.error('Health check: storage is not reachable:', (error as Error).message);
      storage = false;
    }
    res.json({ status: storage ? 'ok' : 'degraded', storage, version: deps.version });
  });

  app.get('/api/auth-config', (_req, res) => {
    res.json(deps.authConfig);
  });

  app.use('/api', createApiRouter({
    verifyToken: deps.verifyToken, jobs: deps.jobs, directory: deps.directory, repo, now, alertsConfigured: deps.alertsConfigured ?? true,
  }));

  if (deps.frontend) {
    app.use(deps.frontend);
  } else if (deps.publicDir) {
    const publicDir = deps.publicDir;
    app.use(express.static(publicDir, {
      index: false,
      setHeaders: (res, file) => res.setHeader('Cache-Control',
        file.includes(`${path.sep}assets${path.sep}`) ? 'public, max-age=31536000, immutable' : 'no-cache'),
    }));
    app.get('/{*path}', (req, res, next) => {
      if (path.extname(req.path)) return next(new HttpError(404, 'notFound', 'Not found'));
      res.setHeader('Cache-Control', 'no-cache');
      res.sendFile('index.html', { root: publicDir });
    });
  }

  app.use((error: unknown, _req: Request, res: Response, next: NextFunction) => {
    if (res.headersSent) return next(error);
    const bodyStatus = (error as { status?: number; type?: string }).type ? (error as { status: number }).status : 0;
    if (error instanceof HttpError) {
      res.status(error.status).json({ error: { code: error.code, message: error.message, fields: error.fields } });
    } else if (bodyStatus >= 400 && bodyStatus < 500) {
      res.status(bodyStatus).json({ error: { code: bodyStatus === 413 ? 'tooLarge' : 'invalidInput', message: 'Invalid request body' } });
    } else {
      console.error('Unhandled error:', error);
      res.status(500).json({ error: { code: 'internal', message: 'Something went wrong' } });
    }
  });

  return app;
}
