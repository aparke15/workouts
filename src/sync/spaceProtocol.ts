import type { LiftDB } from '../db/db';
import type { SpaceSyncOptions } from './engine';
import type { CaptureGoalSource } from './spaceLifecycle';
import { supabaseRemote } from './supabase';

export const captureGoalSource: CaptureGoalSource | undefined = undefined;

export interface SpaceProtocol {
  remote: typeof supabaseRemote;
  sync?: (db: LiftDB, space: string, options: SpaceSyncOptions) => Promise<void>;
  onKeptFailure?: (space: string, error: unknown) => boolean;
}

// The shipped app uses the existing service. Only the in-memory verification
// bundle substitutes a versioned protocol, before either set starts syncing.
export function spaceProtocol(_account: string, _checkAccount: () => void): SpaceProtocol | Promise<SpaceProtocol> {
  return { remote: supabaseRemote };
}
