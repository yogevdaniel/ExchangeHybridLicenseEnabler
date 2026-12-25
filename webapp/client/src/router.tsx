// Small History API router: enough for a handful of pages.
import { useSyncExternalStore, type AnchorHTMLAttributes, type MouseEvent } from 'react';

const listeners = new Set<() => void>();
const notify = () => listeners.forEach((l) => l());
window.addEventListener('popstate', notify);

export function navigate(to: string, options: { replace?: boolean } = {}) {
  window.history[options.replace ? 'replaceState' : 'pushState'](null, '', to);
  notify();
}

export function useLocation() {
  const href = useSyncExternalStore(
    (l) => { listeners.add(l); return () => listeners.delete(l); },
    () => window.location.pathname + window.location.search + window.location.hash,
  );
  const url = new URL(href, window.location.origin);
  return { path: url.pathname.replace(/\/+$/, '') || '/', params: url.searchParams, hash: decodeURIComponent(url.hash.slice(1)) };
}

export function followLink(event: MouseEvent<HTMLElement>, to: string) {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  navigate(to);
}

export function RouterLink({ to, onClick, ...props }: AnchorHTMLAttributes<HTMLAnchorElement> & { to: string }) {
  return <a {...props} href={to} onClick={(e) => { onClick?.(e); followLink(e, to); }} />;
}
