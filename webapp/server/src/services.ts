import type { DirectoryGroup, DirectoryUser } from '../../shared/types.ts';

export interface Jobs {
  start(jobName: string, parameters: Record<string, string>): Promise<void>;
  /** Automation job status, or null when the job does not exist. */
  status(jobName: string): Promise<string | null>;
}

export interface Directory {
  searchUsers(q: string): Promise<DirectoryUser[]>;
  findByUpns(upns: string[]): Promise<DirectoryUser[]>;
  searchGroups(q: string): Promise<DirectoryGroup[]>;
  groupMembers(groupId: string, cap: number): Promise<{ items: DirectoryUser[]; truncated: boolean }>;
}
