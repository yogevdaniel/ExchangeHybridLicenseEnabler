// Tracks engine requests (request row + runbook job) and reports them with toasts.
import { createContext, useCallback, useContext, useRef, type ReactNode } from 'react';
import { Spinner, Toast, ToastBody, ToastTitle, Toaster, useId, useToastController } from '@fluentui/react-components';
import type { RequestView, Submitted } from '../../shared/types.ts';
import { ApiError, useApp } from './api.ts';
import { useI18n } from './prefs.tsx';

type Unchanged = { unchanged: true };
export type SubmitResult = RequestView | 'unchanged' | null;

type Submit = (
  name: string,
  send: () => Promise<Submitted | Unchanged>,
  onProgress?: (view: RequestView) => void,
) => Promise<SubmitResult>;

const RequestsContext = createContext<{ submit: Submit; notifyError: (error: unknown) => void } | null>(null);
export const useRequests = () => useContext(RequestsContext)!;

const POLL_MS = 1500;
const TIMEOUT_MS = 5 * 60_000;
const FAILED_JOBS = ['Failed', 'Stopped', 'Suspended'];
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export function RequestsProvider({ children }: { children: ReactNode }) {
  const toasterId = useId('toaster');
  const { dispatchToast, updateToast } = useToastController(toasterId);
  const { api, refreshAll } = useApp();
  const i18n = useI18n();
  // Async callbacks outlive renders, so read the current language through a ref.
  const tRef = useRef(i18n.t);
  tRef.current = i18n.t;
  const counter = useRef(0);

  const notifyError = useCallback((error: unknown) => {
    const t = tRef.current;
    const code = error instanceof ApiError ? error.code : 'internal';
    dispatchToast(
      <Toast><ToastTitle>{t('common.errorTitle')}</ToastTitle><ToastBody>{t(`errors.${code}`, undefined, t('errors.internal'))}</ToastBody></Toast>,
      { intent: 'error', timeout: 8000 },
    );
  }, [dispatchToast]);

  const submit = useCallback<Submit>(async (name, send, onProgress) => {
    const label = () => tRef.current(`requests.${name}`);
    let submitted: Submitted | Unchanged;
    try {
      submitted = await send();
    } catch (error) {
      notifyError(error);
      return null;
    }
    if ('unchanged' in submitted) return 'unchanged';

    const toastId = `request-${++counter.current}`;
    dispatchToast(
      <Toast>
        <ToastTitle media={<Spinner size="tiny" />}>{tRef.current('requests.submitted', { name: label() })}</ToastTitle>
        <ToastBody>{tRef.current(submitted.jobStarted ? 'requests.waiting' : 'requests.jobNotStarted')}</ToastBody>
      </Toast>,
      { toastId, intent: 'info', timeout: -1 },
    );
    const finish = (intent: 'success' | 'error' | 'warning', title: string, body?: string) => updateToast({
      toastId,
      intent,
      timeout: intent === 'success' ? 5000 : 10000,
      content: <Toast><ToastTitle>{title}</ToastTitle>{body && <ToastBody>{body}</ToastBody>}</Toast>,
    });

    const started = Date.now();
    let failures = 0;
    while (Date.now() - started < TIMEOUT_MS) {
      await sleep(POLL_MS);
      let view: RequestView;
      try {
        view = await api.get<RequestView>(`/requests/${submitted.requestId}`);
        failures = 0;
      } catch (error) {
        if (++failures >= 3) {
          finish('error', tRef.current('requests.failed', { name: label() }));
          notifyError(error);
          return null;
        }
        continue;
      }
      onProgress?.(view);
      if (view.status === 'Done') {
        finish('success', tRef.current('requests.done', { name: label() }));
        refreshAll();
        return view;
      }
      if (view.status === 'Failed') {
        finish('error', tRef.current('requests.failed', { name: label() }), view.result?.error);
        refreshAll();
        return view;
      }
      if (view.jobStatus && FAILED_JOBS.includes(view.jobStatus)) {
        finish('warning', tRef.current('requests.failed', { name: label() }),
          tRef.current('requests.jobFailed', { status: tRef.current(`jobStatus.${view.jobStatus}`) }));
        return view;
      }
    }
    finish('warning', label(), tRef.current('requests.timedOut'));
    return null;
  }, [api, dispatchToast, updateToast, notifyError, refreshAll]);

  return (
    <RequestsContext value={{ submit, notifyError }}>
      {children}
      <Toaster toasterId={toasterId} position="bottom-end" />
    </RequestsContext>
  );
}
