import { useSyncExternalStore } from 'react';
import { syncConfigured } from './config';

/** Sync status for the UI. Kept apart from the Supabase code so showing it doesn't load that. */
export type SyncPhase = 'unconfigured' | 'signed-out' | 'no-space' | 'syncing' | 'idle' | 'offline' | 'error';

export interface SpaceInfo {
  id: string;
  name: string;
  inviteCode: string;
}

export interface SyncStatus {
  phase: SyncPhase;
  message: string;
  email?: string;
  space?: SpaceInfo;
  /** Records changed on this device and not yet pushed. */
  pending: number;
  lastSyncedAt?: number;
}

let status: SyncStatus = syncConfigured()
  ? { phase: 'syncing', message: 'checking…', pending: 0 }
  : { phase: 'unconfigured', message: 'sync is not set up in this build', pending: 0 };
const listeners = new Set<() => void>();

export const getSyncStatus = (): SyncStatus => status;

export function setSyncStatus(patch: Partial<SyncStatus>): void {
  status = { ...status, ...patch };
  for (const l of listeners) l();
}

export function useSyncStatus(): SyncStatus {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => status,
  );
}
