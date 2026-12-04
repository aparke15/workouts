import type { ID } from '../domain/types';
import type { AccountType, SpaceInfo, SpaceRole } from './status';

/*
 * The seam between the space lifecycle (spaceLifecycle.ts) and the server: the calls that
 * decide which spaces an account is in, and its account type. Two adapters: Supabase
 * (supabase.ts) and, for tests, the real schema in PGlite (testRemote.ts). Each is bound to
 * the signed-in account.
 */
export interface SpaceServer {
  /** Spaces this account belongs to, with its role in each. */
  mySpaces(): Promise<SpaceInfo[]>;
  createSpace(name: string, personal?: boolean): Promise<SpaceInfo>;
  /** Throws on a wrong code. */
  joinSpace(code: string): Promise<SpaceInfo>;
  /** Trainer: replaces the invite code (the old one stops working). */
  newInviteCode(space: ID): Promise<SpaceInfo>;
  /** Trainer: removes the client; the program stays, with a new invite code. */
  removeClient(space: ID): Promise<SpaceInfo>;
  /** Client: leaves the trainer. */
  leaveSpace(space: ID): Promise<void>;
  /** Trainer: deletes a client space and everything in it. */
  deleteSpace(space: ID): Promise<void>;
  myAccountType(): Promise<AccountType | null>;
  /** Chosen once; returns what's stored (the first choice wins). */
  setAccountType(type: AccountType): Promise<AccountType | null>;
}

/** A space as the server's functions return it (my_spaces, create_space, join_space, …). */
export interface SpaceRow {
  id: string;
  name: string;
  invite_code: string | null;
  invite_expires_at: string | Date | null;
  personal: boolean;
  trainer_email: string | null;
  role: SpaceRole;
  members: number;
}

export const toSpace = (r: SpaceRow): SpaceInfo => ({
  id: r.id,
  name: r.name,
  inviteCode: r.invite_code ?? undefined,
  inviteExpiresAt: r.invite_expires_at ? new Date(r.invite_expires_at).getTime() : undefined,
  role: r.role,
  personal: r.personal,
  trainerEmail: r.trainer_email ?? undefined,
  members: Number(r.members),
});

export const asAccountType = (v: unknown): AccountType | null => (v === 'trainer' || v === 'individual' ? v : null);
