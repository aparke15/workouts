import type { GoalConflict } from '../db/restoredGoals';
import { trainerName } from '../domain/hiddenEmail';
import { useSyncExternalStore } from 'react';
import { syncConfigured } from './config';
import type { RefusedRecord } from './replicator';

/** Sync status for the UI. Kept apart from the Supabase code so showing it doesn't load that. */
export type SyncPhase = 'unconfigured' | 'starting' | 'signed-out' | 'no-space' | 'syncing' | 'idle' | 'offline' | 'error';

export type SpaceRole = 'trainer' | 'client';

/** Chosen once per account. Trainers can add clients; everyone has their own programs and can join a trainer. */
export type AccountType = 'trainer' | 'individual';

export interface SpaceInfo {
  id: string;
  name: string;
  /** Only the trainer sees it. */
  inviteCode?: string;
  /** Epoch ms; the code stops working after this. */
  inviteExpiresAt?: number;
  role: SpaceRole;
  /** The account's own space: nobody else can join it. */
  personal: boolean;
  trainerEmail?: string;
  members: number;
  /** This account's stay in the space: joining again is a new one. None from a server without depart_space. */
  membership?: string;
}

/** What a space is called from this account's side. */
export function spaceLabel(s: SpaceInfo): string {
  if (s.personal) return 'my programs';
  if (s.role === 'client') return `training with ${trainerName(s.trainerEmail)}`;
  return `${s.name} (client)`;
}

/** Client spaces a trainer could send a program to: every one they train, except the one on this phone. */
export function assignableSpaces(s: Pick<SyncStatus, 'spaces' | 'space' | 'accountType'>): SpaceInfo[] {
  if (s.accountType !== 'trainer') return [];
  return (s.spaces ?? []).filter((x) => x.role === 'trainer' && !x.personal && x.id !== s.space?.id);
}

export interface SyncReview {
  conflict: GoalConflict;
  destination: string;
  account: string;
  session: number;
  space: string;
}

export interface SyncStatus {
  goalReview?: SyncReview;
  phase: SyncPhase;
  message: string;
  email?: string;
  /** Whether Apple is one of this account's ways in, or the only one. */
  apple?: 'linked' | 'only';
  /** undefined: not known yet (offline before it was ever fetched). null: not chosen yet. */
  accountType?: AccountType | null;
  space?: SpaceInfo;
  /** The account `spaces`, `bodyShares` and `checkInShares` are about (spaceList.ts). */
  accountId?: string;
  /** Every space this account belongs to (as of the last time we were online). */
  spaces?: SpaceInfo[];
  /** Client spaces this account shares its body weight with (as of the last sync). */
  bodyShares?: string[];
  /** Client spaces this account shares its weekly check-ins with (as of the last sync). */
  checkInShares?: string[];
  /** Records changed on this device and not yet pushed. */
  pending: number;
  /** Records the server refused: kept on this device, not sent again until they're edited. */
  refused: RefusedRecord[];
  lastSyncedAt?: number;
}

/** When this account last finished a sync on this phone (epoch ms), kept so it shows after a relaunch offline. Goes with the account. */
export const LAST_SYNCED = 'sync.lastSyncedAt';

let status: SyncStatus = syncConfigured()
  ? { phase: 'starting', message: 'checking…', pending: 0, refused: [] }
  : { phase: 'unconfigured', message: 'sync is not set up in this build', pending: 0, refused: [] };
const listeners = new Set<() => void>();

export const getSyncStatus = (): SyncStatus => status;

export function setSyncStatus(patch: Partial<SyncStatus>): void {
  status = { ...status, ...patch };
  const review = status.goalReview;
  if (review && (review.account !== status.accountId || review.space !== status.space?.id ||
      status.phase === 'signed-out' || status.phase === 'idle' || status.phase === 'no-space')) status.goalReview = undefined;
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

/** Clients can log sets but not change programs. Local-only builds can do everything. */
export function useCanEdit(): boolean {
  return useSyncStatus().space?.role !== 'client';
}
