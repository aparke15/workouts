import type { LiftDB } from '../db/db';
import type { SpaceSyncOptions } from './engine';
import { supabaseRemote } from './supabase';

export interface SpaceProtocol {
  remote: typeof supabaseRemote;
  sync?: (db: LiftDB, space: string, options: SpaceSyncOptions) => Promise<void>;
}

// The shipped app uses the existing service. Only the in-memory verification
// bundle substitutes a versioned protocol, before either set starts syncing.
export function spaceProtocol(_account: string, _checkAccount: () => void): SpaceProtocol | Promise<SpaceProtocol> {
  return { remote: supabaseRemote };
}
