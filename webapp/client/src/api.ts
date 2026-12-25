import { createContext, useCallback, useContext, useEffect, useState } from 'react';
import type { Me, Role } from '../../shared/types.ts';
import { ROLES } from '../../shared/types.ts';

export class ApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly fields: string[];
  constructor(status: number, code: string, message: string, fields: string[] = []) {
    super(message);
    this.status = status;
    this.code = code;
    this.fields = fields;
  }
}

export interface Session {
  getToken: () => Promise<string>;
  signOut: () => void;
  devMode: boolean;
}

export function createApi(session: Session) {
  async function call<T>(method: string, path: string, body?: unknown): Promise<T> {
    const token = await session.getToken();
    let res: Response;
    try {
      res = await fetch(`/api${path}`, {
        method,
        headers: { Authorization: `Bearer ${token}`, ...(body !== undefined && { 'Content-Type': 'application/json' }) },
        body: body !== undefined ? JSON.stringify(body) : undefined,
      });
    } catch {
      throw new ApiError(0, 'network', 'Network error');
    }
    const data = await res.json().catch(() => null);
    if (!res.ok) {
      const error = (data as { error?: { code?: string; message?: string; fields?: string[] } } | null)?.error;
      throw new ApiError(res.status, error?.code ?? 'internal', error?.message ?? res.statusText, error?.fields);
    }
    return data as T;
  }
  return {
    get: <T,>(path: string) => call<T>('GET', path),
    post: <T,>(path: string, body: unknown = {}) => call<T>('POST', path, body),
    put: <T,>(path: string, body: unknown) => call<T>('PUT', path, body),
  };
}

export type Api = ReturnType<typeof createApi>;

interface AppContextValue {
  api: Api;
  me: Me;
  session: Session;
  /** Bumped when the engine finishes something, so pages reload their data. */
  revision: number;
  refreshAll: () => void;
  reloadMe: () => Promise<Me | undefined>;
}

export const AppContext = createContext<AppContextValue | null>(null);
export const useApp = () => useContext(AppContext)!;
export const useCan = () => {
  const { me } = useApp();
  return useCallback((role: Role) => ROLES.indexOf(me.role) >= ROLES.indexOf(role), [me.role]);
};

export function useQuery<T>(path: string | null) {
  const { api, revision } = useApp();
  const [state, setState] = useState<{ data?: T; error?: ApiError; loading: boolean }>({ loading: !!path });
  const [nonce, setNonce] = useState(0);
  useEffect(() => {
    if (!path) {
      setState({ loading: false });
      return;
    }
    let cancelled = false;
    setState((s) => ({ ...s, loading: true, error: undefined }));
    api.get<T>(path).then(
      (data) => !cancelled && setState({ data, loading: false }),
      (error: ApiError) => !cancelled && setState((s) => ({ data: s.data, error, loading: false })),
    );
    return () => { cancelled = true; };
  }, [api, path, revision, nonce]);
  const reload = useCallback(() => setNonce((n) => n + 1), []);
  return { ...state, reload };
}

export function useDebounced<T>(value: T, ms = 300): T {
  const [debounced, setDebounced] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setDebounced(value), ms);
    return () => clearTimeout(timer);
  }, [value, ms]);
  return debounced;
}

export function queryString(params: Record<string, string | number | undefined>): string {
  const search = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) if (value !== undefined && value !== '') search.set(key, String(value));
  const s = search.toString();
  return s ? `?${s}` : '';
}
