// Data shapes written by the engine (runbooks\ExLic.Engine.psm1) and returned by the API.
export const ROLES = ['Reader', 'Operator', 'Admin'] as const;
export type Role = (typeof ROLES)[number];

export const STATES = [
  'Queued', 'Blocked', 'Added', 'Protected', 'Migrated', 'Duplicate',
  'Remediating', 'NeedsReview', 'Remediated', 'Kept', 'Removed',
] as const;
export type UserState = (typeof STATES)[number];

export const RUN_ACTIONS = ['Preflight', 'AddBatch', 'Monitor', 'Remediate'] as const;
export type RunAction = (typeof RUN_ACTIONS)[number];

export const USER_ACTIONS = ['dequeue', 'clearBlock', 'recheck'] as const;
export type UserAction = (typeof USER_ACTIONS)[number];

export const ID_LIMIT = 500;

export interface Reason {
  code: string;
  args: string[];
  message?: string;
  fix?: string;
}

export interface Evidence {
  capturedUtc?: string;
  baselineGuid?: string;
  currentGuid?: string;
  itemCount?: number | null;
  userItems?: number | null;
  size?: string | null;
  folders: string[];
  holds: string[];
  licenseSources: string[];
  softDeleted?: { exchangeGuid: string; holds: string[] }[];
  migration?: string | null;
  errors: string[];
}

export interface UserRecord {
  id: string;
  upn: string;
  displayName: string;
  state: UserState;
  source: 'App' | 'Outside';
  reasons: Reason[];
  baselineExchangeGuid?: string;
  exchangeGuid?: string;
  recipientType?: string;
  classification?: '' | 'Migrated' | 'Duplicate' | 'Uncertain';
  evidence?: Evidence | null;
  remediationStep?: string;
  blockReadd?: boolean;
  approvedBy?: string;
  queuedUtc?: string;
  addedUtc?: string;
  protectedUtc?: string;
  remediatedUtc?: string;
  lastCheckedUtc?: string;
  updatedUtc?: string;
}

export type Mode = 'Auto' | 'ApprovalRequired' | 'ReportOnly';
export type ThemePref = 'system' | 'light' | 'dark';
export type Language = 'en' | 'he';

export interface Schedule {
  enabled: boolean;
  days: number[];
  time: string;
  timeZone: string;
}

export interface Settings {
  mode: Mode;
  groupId: string;
  groupName: string;
  skuId: string;
  skuPartNumber: string;
  batchSize: number;
  maxPerDay: number;
  addSchedule: Schedule;
  monitorIntervalMinutes: number;
  protectedIntervalHours: number;
  observationHours: number;
  circuitBreakerThreshold: number;
  treatOrgRetentionAsHold: boolean;
  remediationTimeoutHours: number;
  theme: ThemePref;
  language: Language;
  /** Set once by First Setup; read-only. Empty until then. */
  setupCompletedUtc: string;
  setupCompletedBy: string;
  /** Settings that came from the config file at deployment. */
  setupPrefilled: string[];
}

export interface Alert {
  severity: 'error' | 'warning';
  code: string;
  args: string[];
}

export interface Status {
  paused: boolean;
  pauseReason: string;
  pausedUtc?: string;
  alerts: Alert[];
  counters: { prevented: number; remediated: number };
  lastRunUtc?: string;
  lastRunAction?: string;
  lastRunResult?: string;
  nextRunUtc?: string;
  lastBatchDate?: string;
  addedToday?: number;
}

export interface AuditEntry {
  id: string;
  timeUtc: string;
  actor: string;
  actorType: string;
  action: string;
  targetId: string;
  targetUpn: string;
  result: string;
  details: string;
  before: string;
  after: string;
  runId: string;
}

export interface Metric {
  date: string;
  added: number;
  protected: number;
  blocked: number;
  needsReview: number;
  remediated: number;
  prevented: number;
}

export interface Me {
  oid: string;
  upn: string;
  name: string;
  role: Role;
  setupCompleted: boolean;
}

export interface Dashboard {
  counts: Partial<Record<UserState, number>>;
  counters: Status['counters'];
  progress: { queued: number; added: number; protected: number; total: number };
  paused: boolean;
  pauseReason: string;
  pausedUtc?: string;
  alerts: Alert[];
  lastRunUtc?: string;
  lastRunAction?: string;
  lastRunResult?: string;
  nextRunUtc?: string;
  /** The engine missed several runs. */
  stale: boolean;
  alertsConfigured: boolean;
  mode: Mode;
  recent: AuditEntry[];
}

export interface Page<T> {
  items: T[];
  total: number;
  page: number;
  pageSize: number;
}

export interface ActivityPage extends Page<AuditEntry> {
  actions: string[];
  truncated: boolean;
}

export interface Reports {
  metrics: Metric[];
  blockReasons: { code: string; count: number }[];
  remediations: AuditEntry[];
}

export interface DirectoryUser {
  id: string;
  upn: string;
  displayName: string;
  synced: boolean;
  usageLocation: string | null;
}

export interface Candidate extends DirectoryUser {
  state: UserState | null;
  blocked: boolean;
}

export interface DirectoryGroup {
  id: string;
  displayName: string;
  description: string;
}

export interface PreflightItem {
  id: string;
  upn: string;
  displayName: string;
  passed: boolean;
  reasons: Reason[];
  exchangeGuid?: string;
  recipientType?: string;
}

export interface Submitted {
  requestId: string;
  jobName: string;
  jobStarted: boolean;
}

export interface RequestView {
  id: string;
  type: string;
  status: 'Pending' | 'Done' | 'Failed';
  result: { error?: string; items?: PreflightItem[]; queued?: number; skipped?: string[]; ok?: boolean } | null;
  jobName: string;
  jobStatus: string | null;
  createdUtc: string;
  completedUtc?: string;
}
