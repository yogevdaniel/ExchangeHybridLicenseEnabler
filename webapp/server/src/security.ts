import type { Request, Response, NextFunction, RequestHandler } from 'express';

export class HttpError extends Error {
  readonly status: number;
  readonly code: string;
  readonly fields?: string[];
  constructor(status: number, code: string, message = code, fields?: string[]) {
    super(message);
    this.status = status;
    this.code = code;
    this.fields = fields;
  }
}

const cspDirectives = (frameAncestors: string) => [
  "default-src 'self'",
  "script-src 'self'",
  // Fluent UI (Griffel) injects style rules at runtime.
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data:",
  "font-src 'self'",
  "connect-src 'self' https://login.microsoftonline.com",
  "frame-src 'self' https://login.microsoftonline.com",
  `frame-ancestors ${frameAncestors}`,
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
].join('; ');

// Only the MSAL redirect bridge may be framed, and only by this app (silent token renewal).
export const REDIRECT_PAGE = '/redirect.html';

export function securityHeaders(csp: boolean): RequestHandler {
  return (req, res, next) => {
    const bridge = req.path.toLowerCase() === REDIRECT_PAGE;
    if (csp) res.setHeader('Content-Security-Policy', cspDirectives(bridge ? "'self'" : "'none'"));
    res.setHeader('X-Frame-Options', bridge ? 'SAMEORIGIN' : 'DENY');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
    res.setHeader('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
    next();
  };
}

/** App Service's X-Forwarded-For entries include the port. */
export function clientIp(req: Request): string {
  const ip = req.ip ?? '';
  return /^\d{1,3}(\.\d{1,3}){3}:\d+$/.test(ip) ? ip.slice(0, ip.lastIndexOf(':')) : ip;
}

/** Fixed window, in memory. Good enough for a single small App Service instance. */
export function rateLimit(max: number, key: (req: Request, res: Response) => string, windowMs = 60_000) {
  const hits = new Map<string, { count: number; reset: number }>();
  return (req: Request, res: Response, next: NextFunction) => {
    const now = Date.now();
    if (hits.size > 10_000) for (const [k, v] of hits) if (v.reset <= now) hits.delete(k);
    const k = key(req, res);
    let entry = hits.get(k);
    if (!entry || entry.reset <= now) hits.set(k, (entry = { count: 0, reset: now + windowMs }));
    if (++entry.count > max) {
      res.setHeader('Retry-After', Math.ceil((entry.reset - now) / 1000));
      next(new HttpError(429, 'rateLimited', 'Too many requests'));
      return;
    }
    next();
  };
}
